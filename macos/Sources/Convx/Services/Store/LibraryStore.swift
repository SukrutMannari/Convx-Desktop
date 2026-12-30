import Foundation
import AVFoundation
import SwiftUI

// MARK: - Persistent Local Library, Playlists, History, Stats, Local Music Scanner & Preferences Store

private struct PersistedStoreSnapshot: Codable {
    var tracks: [String: Track]
    var likedTrackIds: [String]
    var savedAlbums: [AlbumItem]
    var savedArtists: [ArtistItem]
    var localPlaylists: [LocalPlaylist]
    var history: [PlayHistoryEntry]
    var playCounts: [String: Int]
    var recentSearches: [String]
    var preferences: ConvxPreferences
    var account: AccountProfile?
    var spotifySession: SpotifySession?
}

@MainActor
public final class LibraryStore: ObservableObject {
    public static let shared = LibraryStore()

    @Published public var tracksById: [String: Track] = [:]
    @Published public var likedTrackIds: [String] = [] // Ordered newest-first
    @Published public var savedAlbums: [AlbumItem] = []
    @Published public var savedArtists: [ArtistItem] = []
    @Published public var localPlaylists: [LocalPlaylist] = []
    @Published public var syncedYouTubePlaylists: [PlaylistItem] = []
    @Published public var history: [PlayHistoryEntry] = []
    @Published public var playCounts: [String: Int] = [:]
    @Published public var recentSearches: [String] = []
    @Published public var localTracks: [Track] = []
    @Published public var isScanningLocalMusic: Bool = false
    @Published public var preferences: ConvxPreferences = ConvxPreferences() {
        didSet {
            EqualizerParameters.shared.update(
                enabled: preferences.eqEnabled,
                preampDB: preferences.eqPreamp,
                gainsDB: preferences.eqBands
            )
            scheduleSave()
        }
    }
    @Published public var account: AccountProfile?
    @Published public var spotifySession: SpotifySession?

    private let storeURL: URL
    private var saveWorkItem: DispatchWorkItem?

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Convx", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.storeURL = dir.appendingPathComponent("library_v1.json")
        load()
        EqualizerParameters.shared.update(
            enabled: preferences.eqEnabled,
            preampDB: preferences.eqPreamp,
            gainsDB: preferences.eqBands
        )
        if let acct = account {
            Task {
                await InnerTubeClient.shared.configureSession(
                    cookie: acct.cookie,
                    visitorData: acct.visitorData,
                    dataSyncId: acct.dataSyncId,
                    countryCode: preferences.regionCountryCode
                )
                await syncYouTubeAccountData()
            }
        }
        if !preferences.localMusicFolders.isEmpty {
            Task { await scanLocalMusicFolders() }
        }
    }

    // MARK: - Computed Collections (Apple Music / Convx Library Views)

    public var likedTracks: [Track] {
        likedTrackIds.compactMap { tracksById[$0] }
    }

    public var allLibraryTracks: [Track] {
        let combined = Array(tracksById.values)
        return combined.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
    }

    public var recentlyAddedTracks: [Track] {
        allLibraryTracks
    }

    public var downloadedTracks: [Track] {
        let ids = DownloadManager.shared.downloadedTrackIds
        return ids.compactMap { tracksById[$0] }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    public var topPlayedTracks: [(track: Track, count: Int)] {
        playCounts
            .compactMap { id, count -> (Track, Int)? in
                guard count > 0, let track = tracksById[id] else { return nil }
                return (track, count)
            }
            .sorted { $0.1 > $1.1 }
    }

    public var historyTracks: [(entry: PlayHistoryEntry, track: Track)] {
        history.compactMap { entry in
            guard let t = tracksById[entry.trackId] else { return nil }
            return (entry, t)
        }
    }

    public var libraryArtistsGrouped: [(name: String, browseId: String?, tracks: [Track])] {
        var map: [String: (browseId: String?, tracks: [Track])] = [:]
        for t in allLibraryTracks {
            let name = t.primaryArtistName
            var entry = map[name] ?? (t.artists.first?.browseId, [])
            entry.tracks.append(t)
            map[name] = entry
        }
        return map.map { ($0.key, $0.value.browseId, $0.value.tracks) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    // MARK: - Mutations

    public func registerTrack(_ track: Track) {
        var updated = track
        if let existing = tracksById[track.id] {
            updated.addedAt = existing.addedAt ?? Date()
            if updated.thumbnailURL == nil { updated.thumbnailURL = existing.thumbnailURL }
            if updated.album == nil { updated.album = existing.album }
            if updated.durationSeconds == nil { updated.durationSeconds = existing.durationSeconds }
        } else {
            updated.addedAt = track.addedAt ?? Date()
        }
        tracksById[track.id] = updated
        scheduleSave()
    }

    public func isLiked(_ trackId: String) -> Bool {
        likedTrackIds.contains(trackId)
    }

    public func toggleLike(_ track: Track) {
        registerTrack(track)
        let nowLiked: Bool
        if let idx = likedTrackIds.firstIndex(of: track.id) {
            likedTrackIds.remove(at: idx)
            nowLiked = false
        } else {
            likedTrackIds.insert(track.id, at: 0)
            nowLiked = true
        }
        scheduleSave()
        if account != nil && !track.isLocal {
            Task { await InnerTubeClient.shared.likeTrack(videoId: track.id, like: nowLiked) }
        }
    }

    public func isAlbumSaved(_ browseId: String) -> Bool {
        savedAlbums.contains(where: { $0.browseId == browseId })
    }

    public func toggleSaveAlbum(_ album: AlbumItem) {
        if let idx = savedAlbums.firstIndex(where: { $0.browseId == album.browseId }) {
            savedAlbums.remove(at: idx)
        } else {
            savedAlbums.insert(album, at: 0)
        }
        scheduleSave()
    }

    public func isArtistSaved(_ browseId: String) -> Bool {
        savedArtists.contains(where: { $0.browseId == browseId })
    }

    public func toggleSaveArtist(_ artist: ArtistItem) {
        if let idx = savedArtists.firstIndex(where: { $0.browseId == artist.browseId }) {
            savedArtists.remove(at: idx)
        } else {
            savedArtists.insert(artist, at: 0)
        }
        scheduleSave()
    }

    public func recordPlay(_ track: Track) {
        registerTrack(track)
        playCounts[track.id, default: 0] += 1
        // Avoid duplicate consecutive entries within 20s
        if let first = history.first, first.trackId == track.id, Date().timeIntervalSince(first.playedAt) < 20 {
            return
        }
        history.insert(PlayHistoryEntry(trackId: track.id, playedAt: Date(), playDurationSeconds: Double(track.durationSeconds ?? 0)), at: 0)
        if history.count > 500 {
            history = Array(history.prefix(500))
        }
        scheduleSave()
    }

    public func recordSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > 20 { recentSearches = Array(recentSearches.prefix(20)) }
        scheduleSave()
    }

    public func clearRecentSearches() {
        recentSearches.removeAll()
        scheduleSave()
    }

    // MARK: - Local Playlists

    @discardableResult
    public func createPlaylist(name: String, description: String = "", initialTracks: [Track] = []) -> LocalPlaylist {
        for t in initialTracks { registerTrack(t) }
        let pl = LocalPlaylist(name: name, description: description, trackIds: initialTracks.map(\.id))
        localPlaylists.insert(pl, at: 0)
        scheduleSave()
        return pl
    }

    public func renamePlaylist(id: String, newName: String) {
        guard let idx = localPlaylists.firstIndex(where: { $0.id == id }) else { return }
        localPlaylists[idx].name = newName
        localPlaylists[idx].updatedAt = Date()
        scheduleSave()
    }

    public func deletePlaylist(id: String) {
        localPlaylists.removeAll { $0.id == id }
        scheduleSave()
    }

    public func addTrack(_ track: Track, toPlaylistId playlistId: String) {
        registerTrack(track)
        guard let idx = localPlaylists.firstIndex(where: { $0.id == playlistId }) else { return }
        if !localPlaylists[idx].trackIds.contains(track.id) {
            localPlaylists[idx].trackIds.append(track.id)
            localPlaylists[idx].updatedAt = Date()
            scheduleSave()
        }
    }

    public func removeTrack(at trackIndex: Int, fromPlaylistId playlistId: String) {
        guard let idx = localPlaylists.firstIndex(where: { $0.id == playlistId }),
              trackIndex >= 0 && trackIndex < localPlaylists[idx].trackIds.count else { return }
        localPlaylists[idx].trackIds.remove(at: trackIndex)
        localPlaylists[idx].updatedAt = Date()
        scheduleSave()
    }

    public func tracks(for playlist: LocalPlaylist) -> [Track] {
        playlist.trackIds.compactMap { tracksById[$0] }
    }

    // MARK: - YouTube Account Session & Sync

    public func connectYouTubeAccount(cookie: String, visitorData: String?, dataSyncId: String?) async {
        await InnerTubeClient.shared.configureSession(
            cookie: cookie,
            visitorData: visitorData,
            dataSyncId: dataSyncId,
            countryCode: preferences.regionCountryCode
        )
        let info = try? await InnerTubeClient.shared.fetchAccountProfile()
        account = AccountProfile(
            name: info?.name ?? "YouTube Music",
            handle: info?.handle,
            email: nil,
            avatarURL: info?.avatarURL,
            cookie: cookie,
            visitorData: visitorData,
            dataSyncId: dataSyncId
        )
        scheduleSave()
        await syncYouTubeAccountData()
    }

    public func signOutYouTubeAccount() {
        account = nil
        syncedYouTubePlaylists = []
        Task {
            await InnerTubeClient.shared.configureSession(cookie: nil, visitorData: nil, dataSyncId: nil, countryCode: preferences.regionCountryCode)
        }
        scheduleSave()
    }

    // MARK: - Spotify Free/Standard Session Persistence

    public func saveSpotifySession(_ session: SpotifySession) {
        spotifySession = session
        scheduleSave()
    }

    public func clearSpotifySession() {
        spotifySession = nil
        scheduleSave()
    }

    public func syncYouTubeAccountData() async {
        guard account != nil else { return }
        if let playlists = try? await InnerTubeClient.shared.fetchLibraryPlaylists() {
            syncedYouTubePlaylists = playlists
        }
        if let liked = try? await InnerTubeClient.shared.fetchLikedSongs() {
            for t in liked.reversed() {
                registerTrack(t)
                if !likedTrackIds.contains(t.id) {
                    likedTrackIds.insert(t.id, at: 0)
                }
            }
            scheduleSave()
        }
    }

    // MARK: - Local Music Folder Scanner (MP3, M4A, FLAC, WAV, ALAC)

    public func addLocalMusicFolder(_ url: URL) {
        let path = url.path
        if !preferences.localMusicFolders.contains(path) {
            preferences.localMusicFolders.append(path)
        }
        Task { await scanLocalMusicFolders() }
    }

    public func removeLocalMusicFolder(_ path: String) {
        preferences.localMusicFolders.removeAll { $0 == path }
        Task { await scanLocalMusicFolders() }
    }

    public func scanLocalMusicFolders() async {
        let folders = preferences.localMusicFolders
        guard !folders.isEmpty else {
            localTracks = []
            return
        }
        isScanningLocalMusic = true
        defer { isScanningLocalMusic = false }

        let supportedExts: Set<String> = ["mp3", "m4a", "flac", "wav", "aiff", "aac", "alac", "mp4", "caf"]
        var found: [Track] = []

        for folderPath in folders {
            let folderURL = URL(fileURLWithPath: folderPath)
            guard let enumerator = FileManager.default.enumerator(
                at: folderURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            let fileURLs = enumerator.allObjects.compactMap { $0 as? URL }
                .filter { supportedExts.contains($0.pathExtension.lowercased()) }

            for fileURL in fileURLs {
                let track = await Self.readLocalTrackMetadata(fileURL: fileURL)
                found.append(track)
            }
        }

        found.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        localTracks = found
        for t in found { tracksById[t.id] = t }
        scheduleSave()
    }

    private static func readLocalTrackMetadata(fileURL: URL) async -> Track {
        let asset = AVURLAsset(url: fileURL)
        var title = fileURL.deletingPathExtension().lastPathComponent
        var artist = "Unknown Artist"
        var albumName: String?
        var durationSec: Int?

        if let dur = try? await asset.load(.duration), dur.seconds.isFinite && dur.seconds > 0 {
            durationSec = Int(dur.seconds.rounded())
        }
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey else { continue }
                if let val = try? await item.load(.stringValue), !val.isEmpty {
                    switch key {
                    case .commonKeyTitle: title = val
                    case .commonKeyArtist: artist = val
                    case .commonKeyAlbumName: albumName = val
                    default: break
                    }
                }
            }
        }

        let id = "local:\(fileURL.path.hashValue)"
        return Track(
            id: id,
            title: title,
            artists: [ArtistRef(name: artist)],
            album: albumName.map { AlbumRef(name: $0, browseId: "local_album:\($0)") },
            durationSeconds: durationSec,
            thumbnailURL: nil,
            isExplicit: false,
            localFileURL: fileURL.path,
            audioQualityLabel: fileURL.pathExtension.uppercased(),
            addedAt: Date()
        )
    }

    // MARK: - Persistence

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.saveNow()
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private func saveNow() {
        let snap = PersistedStoreSnapshot(
            tracks: tracksById,
            likedTrackIds: likedTrackIds,
            savedAlbums: savedAlbums,
            savedArtists: savedArtists,
            localPlaylists: localPlaylists,
            history: history,
            playCounts: playCounts,
            recentSearches: recentSearches,
            preferences: preferences,
            account: account,
            spotifySession: spotifySession
        )
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: storeURL, options: .atomic)
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let snap = try? JSONDecoder().decode(PersistedStoreSnapshot.self, from: data) else {
            return
        }
        self.tracksById = snap.tracks
        self.likedTrackIds = snap.likedTrackIds
        self.savedAlbums = snap.savedAlbums
        self.savedArtists = snap.savedArtists
        self.localPlaylists = snap.localPlaylists
        self.history = snap.history
        self.playCounts = snap.playCounts
        self.recentSearches = snap.recentSearches
        self.preferences = snap.preferences
        self.account = snap.account
        self.spotifySession = snap.spotifySession
    }
}
