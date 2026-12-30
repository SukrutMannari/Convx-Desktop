import SwiftUI
import AppKit

// MARK: - Album Detail Screen (Exact macOS Music.app Layout)

public struct AlbumDetailView: View {
    @EnvironmentObject private var appState: AppState
    let album: AlbumItem

    @State private var detail: AlbumDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Hero Header
                HStack(alignment: .bottom, spacing: 28) {
                    CachedArtworkView(url: detail?.album.artworkURL ?? album.artworkURL, cornerRadius: 14)
                        .frame(width: 232, height: 232)
                        .shadow(color: .black.opacity(0.26), radius: 20, y: 10)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(detail?.album.title ?? album.title)
                            .font(appState.appFont(size: 28, weight: .bold))
                            .lineLimit(2)

                        if let firstArtist = (detail?.album.artists ?? album.artists).first, let bid = firstArtist.browseId {
                            Button {
                                appState.openArtist(browseId: bid, name: firstArtist.name)
                            } label: {
                                Text((detail?.album ?? album).artistDisplay)
                                    .font(appState.appFont(size: 20, weight: .medium))
                                    .foregroundStyle(appState.effectiveAccentColor)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text((detail?.album ?? album).artistDisplay)
                                .font(appState.appFont(size: 20, weight: .medium))
                                .foregroundStyle(appState.effectiveAccentColor)
                        }

                        Text(detail?.subtitle ?? (album.year ?? "Album"))
                            .font(appState.appFont(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)

                        if let desc = detail?.description, !desc.isEmpty {
                            Text(desc)
                                .font(appState.appFont(size: 12.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                                .padding(.top, 2)
                        }

                        Spacer(minLength: 10)

                        // Apple Music Action Row
                        HStack(spacing: 12) {
                            Button {
                                if let tracks = detail?.tracks, !tracks.isEmpty {
                                    appState.player.playQueue(tracks, startingAt: 0, shuffled: false)
                                }
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 112, height: 34)
                                    .background(appState.effectiveAccentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                if let tracks = detail?.tracks, !tracks.isEmpty {
                                    appState.player.playQueue(tracks, startingAt: 0, shuffled: true)
                                }
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                    .foregroundStyle(appState.effectiveAccentColor)
                                    .frame(width: 112, height: 34)
                                    .convxGlass(in: RoundedRectangle(cornerRadius: 8, style: .continuous), style: appState.library.preferences.glassStyle, interactive: true)
                            }
                            .buttonStyle(.plain)

                            let saved = appState.library.isAlbumSaved(album.browseId)
                            Button {
                                appState.library.toggleSaveAlbum(detail?.album ?? album)
                                appState.showToast(saved ? "Removed from Library" : "Added to Library")
                            } label: {
                                Image(systemName: saved ? "checkmark" : "plus")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(saved ? appState.effectiveAccentColor : .primary)
                                    .frame(width: 34, height: 34)
                                    .convxGlass(in: Circle(), style: appState.library.preferences.glassStyle, interactive: true)
                            }
                            .buttonStyle(.plain)
                            .help(saved ? "In Library" : "Add to Library")

                            if let tracks = detail?.tracks, !tracks.isEmpty {
                                Button {
                                    for t in tracks {
                                        appState.library.registerTrack(t)
                                        DownloadManager.shared.download(t, quality: appState.library.preferences.audioQuality)
                                    }
                                    appState.showToast("Downloading \(tracks.count) tracks offline")
                                } label: {
                                    Image(systemName: "arrow.down.circle")
                                        .font(.system(size: 15, weight: .semibold))
                                        .frame(width: 34, height: 34)
                                        .convxGlass(in: Circle(), style: appState.library.preferences.glassStyle, interactive: true)
                                }
                                .buttonStyle(.plain)
                                .help("Download Album Offline")
                            }
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
                .padding(.top, 20)

                Divider().padding(.horizontal, 28)

                if isLoading {
                    ProgressView("Loading tracks...")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else if let tracks = detail?.tracks {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                            TrackRowView(
                                track: track,
                                indexNumber: idx + 1,
                                showArtwork: false,
                                showAlbumColumn: false,
                                isStriped: idx % 2 == 1
                            ) {
                                appState.player.playQueue(tracks, startingAt: idx, shuffled: false)
                            }
                        }
                    }
                    .padding(.horizontal, 20)

                    // Footer metadata
                    let totalSecs = tracks.compactMap(\.durationSeconds).reduce(0, +)
                    Text("\(tracks.count) songs, \(totalSecs / 60) minutes")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 28)
                        .padding(.top, 4)

                    if let related = detail?.relatedSections {
                        ForEach(related) { sec in
                            HorizontalShelfView(section: sec)
                                .padding(.top, 12)
                        }
                    }
                } else if let err = errorMessage {
                    ContentUnavailableView("Could Not Load Album", systemImage: "exclamationmark.triangle", description: Text(err))
                }
            }
            .padding(.bottom, 120)
        }
        .task(id: album.browseId) {
            isLoading = true
            do {
                detail = try await InnerTubeClient.shared.fetchAlbum(browseId: album.browseId)
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

// MARK: - Remote Playlist Detail Screen

public struct RemotePlaylistDetailView: View {
    @EnvironmentObject private var appState: AppState
    let playlist: PlaylistItem

    @State private var detail: PlaylistDetail?
    @State private var isLoading = true

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .bottom, spacing: 28) {
                    CachedArtworkView(url: detail?.playlist.artworkURL ?? playlist.artworkURL, cornerRadius: 14)
                        .frame(width: 224, height: 224)
                        .shadow(color: .black.opacity(0.24), radius: 18, y: 8)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("PLAYLIST")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.9)
                            .foregroundStyle(.secondary)
                        Text(detail?.playlist.title ?? playlist.title)
                            .font(appState.appFont(size: 28, weight: .bold))
                            .lineLimit(2)
                        Text(detail?.subtitle ?? (playlist.author ?? "YouTube Music"))
                            .font(appState.appFont(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                        if let desc = detail?.description, !desc.isEmpty {
                            Text(desc)
                                .font(appState.appFont(size: 12.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                        Spacer(minLength: 10)
                        HStack(spacing: 12) {
                            Button {
                                if let tracks = detail?.tracks, !tracks.isEmpty {
                                    appState.player.playQueue(tracks)
                                }
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 112, height: 34)
                                    .background(appState.effectiveAccentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                if let tracks = detail?.tracks, !tracks.isEmpty {
                                    appState.player.playQueue(tracks, shuffled: true)
                                }
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                    .foregroundStyle(appState.effectiveAccentColor)
                                    .frame(width: 112, height: 34)
                                    .convxGlass(in: RoundedRectangle(cornerRadius: 8, style: .continuous), style: appState.library.preferences.glassStyle, interactive: true)
                            }
                            .buttonStyle(.plain)

                            Button {
                                if let tracks = detail?.tracks, !tracks.isEmpty {
                                    let saved = appState.library.createPlaylist(name: detail?.playlist.title ?? playlist.title, initialTracks: tracks)
                                    appState.showToast("Saved \"\(saved.name)\" to Library")
                                }
                            } label: {
                                Label("Save Copy", systemImage: "plus")
                                    .font(appState.appFont(size: 13, weight: .medium))
                                    .padding(.horizontal, 14)
                                    .frame(height: 34)
                                    .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle, interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
                .padding(.top, 20)

                Divider().padding(.horizontal, 28)

                if isLoading {
                    ProgressView("Loading playlist...")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else if let tracks = detail?.tracks {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                            TrackRowView(track: track, showArtwork: true, showAlbumColumn: true, isStriped: idx % 2 == 1) {
                                appState.player.playQueue(tracks, startingAt: idx)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 120)
        }
        .task(id: playlist.browseId) {
            isLoading = true
            detail = try? await InnerTubeClient.shared.fetchPlaylist(browseId: playlist.browseId)
            isLoading = false
        }
    }
}

// MARK: - Artist Detail Screen (Apple Music Full-Bleed Banner)

public struct ArtistDetailView: View {
    @EnvironmentObject private var appState: AppState
    let artist: ArtistItem

    @State private var detail: ArtistDetail?
    @State private var isLoading = true

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // Full-Bleed Artist Banner
                ZStack(alignment: .bottomLeading) {
                    CachedArtworkView(
                        url: detail?.bannerURL ?? artist.artworkURL,
                        cornerRadius: 0,
                        placeholderSymbol: "music.mic"
                    )
                    .frame(height: 290)
                    .clipped()

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.35), .black.opacity(0.84)],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    HStack(alignment: .bottom, spacing: 18) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(detail?.artist.name ?? artist.name)
                                .font(appState.appFont(size: 40, weight: .bold))
                                .foregroundStyle(.white)
                            if let subs = detail?.subscriberCount, !subs.isEmpty {
                                Text(subs)
                                    .font(appState.appFont(size: 13.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.82))
                            }
                        }
                        Spacer()
                        HStack(spacing: 10) {
                            Button {
                                if let songs = detail?.topSongs, !songs.isEmpty {
                                    appState.player.playQueue(songs)
                                }
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 9)
                                    .background(appState.effectiveAccentColor, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                if let first = detail?.topSongs.first {
                                    appState.player.play(track: first, startRadioIfSingle: true)
                                    appState.showToast("Started \(artist.name) Radio")
                                }
                            } label: {
                                Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 9)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            let saved = appState.library.isArtistSaved(artist.browseId)
                            Button {
                                appState.library.toggleSaveArtist(detail?.artist ?? artist)
                                appState.showToast(saved ? "Removed Favorite Artist" : "Favorited Artist")
                            } label: {
                                Image(systemName: saved ? "star.fill" : "star")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(saved ? .yellow : .white)
                                    .frame(width: 36, height: 36)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(28)
                }
                .frame(height: 290)

                if isLoading {
                    ProgressView("Loading artist...")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                } else if let detail {
                    if !detail.topSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeaderView(title: "Top Songs")
                            LazyVStack(spacing: 2) {
                                ForEach(Array(detail.topSongs.enumerated()), id: \.element.id) { idx, track in
                                    TrackRowView(track: track, showArtwork: true, showAlbumColumn: true, isStriped: idx % 2 == 1) {
                                        appState.player.playQueue(detail.topSongs, startingAt: idx)
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }

                    ForEach(detail.sections) { sec in
                        HorizontalShelfView(section: sec)
                    }

                    if let about = detail.description, !about.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionHeaderView(title: "About \(detail.artist.name)")
                            Text(about)
                                .font(appState.appFont(size: 13.5))
                                .foregroundStyle(.secondary)
                                .lineSpacing(4)
                                .padding(.horizontal, 28)
                        }
                    }
                }
            }
            .padding(.bottom, 120)
        }
        .task(id: artist.browseId) {
            isLoading = true
            detail = try? await InnerTubeClient.shared.fetchArtist(browseId: artist.browseId)
            isLoading = false
        }
    }
}

// MARK: - Mood / Genre Browse Page

public struct MoodBrowseDetailView: View {
    @EnvironmentObject private var appState: AppState
    let mood: MoodCategory

    @State private var pageTitle: String = ""
    @State private var sections: [HomeSection] = []
    @State private var isLoading = true

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                Text(pageTitle.isEmpty ? mood.title : pageTitle)
                    .font(appState.appFont(size: 32, weight: .bold))
                    .padding(.horizontal, 28)
                    .padding(.top, 16)

                if isLoading {
                    ProgressView("Loading \(mood.title)...")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else {
                    ForEach(sections) { sec in
                        if sec.isQuickPicks {
                            QuickPicksSectionView(section: sec)
                        } else {
                            HorizontalShelfView(section: sec)
                        }
                    }
                }
            }
            .padding(.bottom, 120)
        }
        .task(id: mood.id) {
            isLoading = true
            if let res = try? await InnerTubeClient.shared.fetchBrowse(browseId: mood.browseId, params: mood.params) {
                pageTitle = res.title
                sections = res.sections
            }
            isLoading = false
        }
    }
}

// MARK: - Local Playlist Detail Screen

public struct LocalPlaylistDetailView: View {
    @EnvironmentObject private var appState: AppState
    let playlistId: String

    @State private var isRenaming = false
    @State private var renameDraft = ""

    private var playlist: LocalPlaylist? {
        appState.library.localPlaylists.first(where: { $0.id == playlistId })
    }

    public var body: some View {
        if let playlist {
            let tracks = appState.library.tracks(for: playlist)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .bottom, spacing: 26) {
                        ZStack {
                            if let url = tracks.first?.highResArtworkURL {
                                CachedArtworkView(url: url, cornerRadius: 14)
                            } else {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(LinearGradient(colors: [appState.effectiveAccentColor.opacity(0.75), .purple.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                                    .overlay {
                                        Image(systemName: "music.note.list")
                                            .font(.system(size: 54))
                                            .foregroundStyle(.white.opacity(0.9))
                                    }
                            }
                        }
                        .frame(width: 210, height: 210)
                        .shadow(color: .black.opacity(0.22), radius: 16, y: 8)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("PLAYLIST")
                                .font(.system(size: 11, weight: .bold))
                                .tracking(1)
                                .foregroundStyle(.secondary)
                            Text(playlist.name)
                                .font(appState.appFont(size: 28, weight: .bold))
                            Text("\(tracks.count) songs")
                                .font(appState.appFont(size: 13.5))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 10)
                            HStack(spacing: 10) {
                                Button {
                                    if !tracks.isEmpty { appState.player.playQueue(tracks) }
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                        .font(appState.appFont(size: 13.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 108, height: 34)
                                        .background(appState.effectiveAccentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    if !tracks.isEmpty { appState.player.playQueue(tracks, shuffled: true) }
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .font(appState.appFont(size: 13.5, weight: .semibold))
                                        .foregroundStyle(appState.effectiveAccentColor)
                                        .frame(width: 108, height: 34)
                                        .convxGlass(in: RoundedRectangle(cornerRadius: 8, style: .continuous), style: appState.library.preferences.glassStyle, interactive: true)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    renameDraft = playlist.name
                                    isRenaming = true
                                } label: {
                                    Image(systemName: "pencil")
                                        .frame(width: 34, height: 34)
                                        .convxGlass(in: Circle(), style: appState.library.preferences.glassStyle, interactive: true)
                                }
                                .buttonStyle(.plain)
                                .help("Rename Playlist")

                                Button {
                                    appState.library.deletePlaylist(id: playlist.id)
                                    appState.selectSidebar(.songs)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(.red)
                                        .frame(width: 34, height: 34)
                                        .convxGlass(in: Circle(), style: appState.library.preferences.glassStyle, interactive: true)
                                }
                                .buttonStyle(.plain)
                                .help("Delete Playlist")
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 20)

                    Divider().padding(.horizontal, 28)

                    if tracks.isEmpty {
                        ContentUnavailableView(
                            "Playlist is Empty",
                            systemImage: "music.note.list",
                            description: Text("Right-click any song anywhere in Convx and choose \"Add to Playlist\".")
                        )
                        .padding(.top, 36)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                                TrackRowView(
                                    track: track,
                                    showArtwork: true,
                                    showAlbumColumn: true,
                                    isStriped: idx % 2 == 1,
                                    onPlay: { appState.player.playQueue(tracks, startingAt: idx) },
                                    onRemoveFromPlaylist: {
                                        appState.library.removeTrack(at: idx, fromPlaylistId: playlist.id)
                                    }
                                )
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                .padding(.bottom, 120)
            }
            .alert("Rename Playlist", isPresented: $isRenaming) {
                TextField("Playlist Name", text: $renameDraft)
                Button("Save") {
                    if !renameDraft.trimmingCharacters(in: .whitespaces).isEmpty {
                        appState.library.renamePlaylist(id: playlist.id, newName: renameDraft.trimmingCharacters(in: .whitespaces))
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        } else {
            ContentUnavailableView("Playlist Not Found", systemImage: "music.note.list")
        }
    }
}

// MARK: - Library Screens (Apple Music macOS Library Hierarchy)

public struct LibraryTrackListView: View {
    @EnvironmentObject private var appState: AppState
    let title: String
    let subtitle: String
    let symbol: String
    let tracks: [Track]
    let emptyHint: String

    @State private var filterText = ""

    private var filtered: [Track] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return tracks }
        return tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q)
            || $0.artistDisplay.localizedCaseInsensitiveContains(q)
            || ($0.album?.name.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(appState.appFont(size: 32, weight: .bold))
                        Text("\(filtered.count) songs • \(subtitle)")
                            .font(appState.appFont(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !filtered.isEmpty {
                        HStack(spacing: 10) {
                            TextField("Filter...", text: $filterText)
                                .textFieldStyle(.plain)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(width: 190)
                                .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle)

                            Button {
                                appState.player.playQueue(filtered)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                                    .font(appState.appFont(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(appState.effectiveAccentColor, in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                appState.player.playQueue(filtered, shuffled: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(appState.appFont(size: 13, weight: .semibold))
                                    .foregroundStyle(appState.effectiveAccentColor)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle, interactive: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                if filtered.isEmpty {
                    ContentUnavailableView(title, systemImage: symbol, description: Text(emptyHint))
                        .padding(.top, 48)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(filtered.enumerated()), id: \.element.id) { idx, track in
                            TrackRowView(track: track, showArtwork: true, showAlbumColumn: true, isStriped: idx % 2 == 1) {
                                appState.player.playQueue(filtered, startingAt: idx)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 120)
        }
    }
}

public struct LibraryAlbumsGridView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Albums")
                    .font(appState.appFont(size: 32, weight: .bold))
                    .padding(.horizontal, 28)
                    .padding(.top, 16)

                if appState.library.savedAlbums.isEmpty {
                    ContentUnavailableView(
                        "No Saved Albums Yet",
                        systemImage: "square.stack",
                        description: Text("Open any album and tap + to add it to your macOS Convx library.")
                    )
                    .padding(.top, 56)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 200), spacing: 20)], spacing: 24) {
                        ForEach(appState.library.savedAlbums) { album in
                            MusicCardView(item: .album(album), size: 172)
                        }
                    }
                    .padding(.horizontal, 28)
                }
            }
            .padding(.bottom, 120)
        }
    }
}

public struct LibraryArtistsListView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Artists")
                    .font(appState.appFont(size: 32, weight: .bold))
                    .padding(.horizontal, 28)
                    .padding(.top, 16)

                if !appState.library.savedArtists.isEmpty {
                    SectionHeaderView(title: "Favorited Artists")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 185), spacing: 18)], spacing: 22) {
                        ForEach(appState.library.savedArtists) { artist in
                            MusicCardView(item: .artist(artist), size: 152)
                        }
                    }
                    .padding(.horizontal, 28)
                }

                let grouped = appState.library.libraryArtistsGrouped
                if !grouped.isEmpty {
                    SectionHeaderView(title: "Artists in Your Library")
                    LazyVStack(spacing: 4) {
                        ForEach(grouped, id: \.name) { entry in
                            HStack(spacing: 12) {
                                CachedArtworkView(url: entry.tracks.first?.thumbnailSmallURL, cornerRadius: 20, isCircular: true, placeholderSymbol: "music.mic")
                                    .frame(width: 42, height: 42)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(appState.appFont(size: 14, weight: .semibold))
                                    Text("\(entry.tracks.count) song\(entry.tracks.count == 1 ? "" : "s")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Play") {
                                    appState.player.playQueue(entry.tracks)
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(appState.effectiveAccentColor)
                                .font(.system(size: 12.5, weight: .semibold))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if let bid = entry.browseId {
                                    appState.openArtist(browseId: bid, name: entry.name)
                                } else {
                                    appState.player.playQueue(entry.tracks)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                } else if appState.library.savedArtists.isEmpty {
                    ContentUnavailableView(
                        "No Artists Yet",
                        systemImage: "music.mic",
                        description: Text("Artists from tracks you play, favorite, or scan locally appear here.")
                    )
                    .padding(.top, 56)
                }
            }
            .padding(.bottom, 120)
        }
    }
}

public struct LocalMusicLibraryView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local Music")
                            .font(appState.appFont(size: 32, weight: .bold))
                        Text("MP3, M4A, FLAC, WAV & ALAC files directly from your Mac")
                            .font(appState.appFont(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 10) {
                        Button {
                            chooseLocalFolder()
                        } label: {
                            Label("Add Folder", systemImage: "folder.badge.plus")
                                .font(appState.appFont(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(appState.effectiveAccentColor, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task { await appState.library.scanLocalMusicFolders() }
                        } label: {
                            if appState.library.isScanningLocalMusic {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Rescan", systemImage: "arrow.clockwise")
                                    .font(appState.appFont(size: 13, weight: .medium))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                            }
                        }
                        .buttonStyle(.plain)
                        .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle, interactive: true)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                if !appState.library.preferences.localMusicFolders.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(appState.library.preferences.localMusicFolders, id: \.self) { folder in
                                HStack(spacing: 6) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(appState.effectiveAccentColor)
                                    Text(URL(fileURLWithPath: folder).lastPathComponent)
                                        .font(.caption.weight(.medium))
                                    Button {
                                        appState.library.removeLocalMusicFolder(folder)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle)
                            }
                        }
                        .padding(.horizontal, 28)
                    }
                }

                if appState.library.localTracks.isEmpty {
                    ContentUnavailableView(
                        "No Local Music Added",
                        systemImage: "desktopcomputer",
                        description: Text("Click \"Add Folder\" to import your Mac's ~/Music or lossless FLAC folders into Convx.")
                    )
                    .padding(.top, 48)
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(appState.library.localTracks.enumerated()), id: \.element.id) { idx, track in
                            TrackRowView(track: track, showArtwork: true, showAlbumColumn: true, isStriped: idx % 2 == 1) {
                                appState.player.playQueue(appState.library.localTracks, startingAt: idx)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 120)
        }
    }

    private func chooseLocalFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Music Folder"
        if panel.runModal() == .OK, let url = panel.url {
            appState.library.addLocalMusicFolder(url)
        }
    }
}

public struct HistoryAndStatsView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                Text("History & Replay Stats")
                    .font(appState.appFont(size: 32, weight: .bold))
                    .padding(.horizontal, 28)
                    .padding(.top, 16)

                let topTracks = Array(appState.library.topPlayedTracks.prefix(8))
                if !topTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeaderView(title: "Most Played", strapline: "CONVX REPLAY")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 16) {
                                ForEach(topTracks, id: \.track.id) { entry in
                                    VStack(alignment: .leading, spacing: 6) {
                                        MusicCardView(item: .song(entry.track), size: 156)
                                        Text("\(entry.count) plays")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(appState.effectiveAccentColor)
                                    }
                                }
                            }
                            .padding(.horizontal, 28)
                        }
                    }
                }

                let hist = appState.library.historyTracks
                if hist.isEmpty {
                    ContentUnavailableView(
                        "No Listening History Yet",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Tracks you play in Convx will appear here along with your top listening insights.")
                    )
                    .padding(.top, 48)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeaderView(title: "Recently Played")
                        LazyVStack(spacing: 2) {
                            ForEach(Array(hist.prefix(80).enumerated()), id: \.element.entry.id) { idx, pair in
                                TrackRowView(track: pair.track, showArtwork: true, showAlbumColumn: true, isStriped: idx % 2 == 1) {
                                    appState.player.play(track: pair.track)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }
            .padding(.bottom, 120)
        }
    }
}
