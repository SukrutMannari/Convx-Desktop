import Foundation
import SwiftUI
import Combine

// MARK: - Central Application Coordinator

@MainActor
public final class AppState: ObservableObject {
    public static let shared = AppState()

    public var player = AudioPlayerManager.shared
    public var library = LibraryStore.shared
    public var downloads = DownloadManager.shared

    // Navigation
    @Published public var selectedSidebar: SidebarDestination? = .home
    @Published public var navPath = NavigationPath()

    // Search
    @Published public var searchQuery: String = ""
    @Published public var searchScope: SearchScopeFilter = .all
    @Published public var searchSuggestions: [String] = []
    @Published public var searchResults: SearchResultsBundle?
    @Published public var isSearching: Bool = false

    // Overlays & Inspector (macOS Music.app Right Drawer + Full-Screen Player)
    @Published public var showInspector: Bool = false
    @Published public var inspectorTab: InspectorTab = .lyrics
    @Published public var showFullScreenPlayer: Bool = false
    @Published public var fullScreenShowsLyrics: Bool = true
    @Published public var showLoginSheet: Bool = false
    @Published public var showSpotifyLoginSheet: Bool = false
    @Published public var showNewPlaylistAlert: Bool = false
    @Published public var newPlaylistName: String = ""
    @Published public var showEqualizerPopover: Bool = false
    @Published public var showSettingsWindow: Bool = false

    // Current Track Lyrics & Motion Canvas
    @Published public var currentLyrics: LoadedLyrics?
    @Published public var isLoadingLyrics: Bool = false
    @Published public var currentMotionArtworkURL: URL?

    // Cached Browse Feeds
    @Published public var homeFeed: HomeFeed?
    @Published public var selectedHomeChip: HomeChip?
    @Published public var isLoadingHome: Bool = false
    @Published public var homeError: String?

    @Published public var exploreFeed: ExploreFeed?
    @Published public var isLoadingExplore: Bool = false

    @Published public var chartsSections: [HomeSection] = []
    @Published public var isLoadingCharts: Bool = false

    // Spotify Free/Standard Account State
    @Published public var spotifyPlaylists: [SpotifyPlaylistModel] = []
    @Published public var spotifyHomeShelves: [SpotifyHomeShelf] = []
    @Published public var spotifyLikedCount: Int = 0
    @Published public var isLoadingSpotify: Bool = false
    @Published public var spotifyError: String?
    @Published public var spotifyImportProgress: SpotifyImportProgress?

    private var spotifyHarvester: SpotifyTokenHarvester?
    private var spotifyImportTask: Task<Void, Never>?

    public var isSpotifyConnected: Bool {
        guard let sp = library.spotifySession else { return false }
        return !sp.spDc.isEmpty
    }

    // Toast feedback
    @Published public var toastMessage: String?

    private var lyricsTask: Task<Void, Never>?
    private var canvasTask: Task<Void, Never>?
    private var suggestionTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    public init() {
        ConvxFonts.registerBundledFonts()

        player.preferencesProvider = { [weak self] in
            self?.library.preferences ?? ConvxPreferences()
        }
        player.onTrackStarted = { [weak self] track in
            guard let self else { return }
            self.library.recordPlay(track)
            self.loadTrackExtras(for: track)
        }
        player.onTrackLikedToggle = { [weak self] track in
            self?.library.toggleLike(track)
        }

        // Forward nested ObservableObject changes selectively where needed for Accent
        library.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        player.$artworkPalette
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        if let sp = library.spotifySession, sp.isTokenValid {
            Task { await SpotifyService.shared.configure(accessToken: sp.accessToken, clientId: sp.clientId) }
        }
    }

    public var effectiveAccentColor: Color {
        switch library.preferences.accentTheme {
        case .dynamicArtwork:
            return player.currentTrack != nil ? player.artworkPalette.accent : ConvxColors.appleMusicRed
        default:
            return library.preferences.accentTheme.baseColor
        }
    }

    public func appFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        ConvxFonts.font(library.preferences.fontChoice, size: size, weight: weight)
    }

    // MARK: - Navigation Helpers

    public func selectSidebar(_ destination: SidebarDestination) {
        selectedSidebar = destination
        navPath = NavigationPath()
    }

    public func open(_ item: BrowseCardItem) {
        switch item {
        case .song(let track):
            player.play(track: track)
        case .album(let album):
            navPath.append(DetailRoute.album(album))
        case .artist(let artist):
            navPath.append(DetailRoute.artist(artist))
        case .playlist(let playlist):
            navPath.append(DetailRoute.playlist(playlist))
        }
    }

    public func openAlbum(_ album: AlbumItem) {
        navPath.append(DetailRoute.album(album))
    }

    public func openArtist(browseId: String, name: String) {
        let item = ArtistItem(browseId: browseId, name: name, subtitle: nil, thumbnailURL: nil, shuffleEndpointId: nil, radioEndpointId: nil)
        navPath.append(DetailRoute.artist(item))
    }

    public func openPlaylist(_ playlist: PlaylistItem) {
        navPath.append(DetailRoute.playlist(playlist))
    }

    public func openMood(_ mood: MoodCategory) {
        navPath.append(DetailRoute.mood(mood))
    }

    public func toggleLyricsUI() {
        if library.preferences.oneTapFullScreenLyrics {
            fullScreenShowsLyrics = true
            withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                showFullScreenPlayer.toggle()
            }
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                if showInspector && inspectorTab == .lyrics {
                    showInspector = false
                } else {
                    inspectorTab = .lyrics
                    showInspector = true
                }
            }
        }
    }

    public func toggleQueueUI() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            if showInspector && inspectorTab == .queue {
                showInspector = false
            } else {
                inspectorTab = .queue
                showInspector = true
            }
        }
    }

    public func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { toastMessage = message }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) { toastMessage = nil }
        }
    }

    // MARK: - Feed Loaders

    public func loadHome(chip: HomeChip? = nil, force: Bool = false) async {
        if !force && chip == nil && homeFeed != nil { return }
        isLoadingHome = true
        homeError = nil
        selectedHomeChip = chip
        do {
            var feed = try await InnerTubeClient.shared.fetchHome(params: chip?.params)
            // Automatically fetch first continuation when initial feed is short so Home feels rich like Music.app
            if feed.sections.count < 4, let cont = feed.continuation {
                if let more = try? await InnerTubeClient.shared.fetchHome(continuation: cont) {
                    feed = HomeFeed(
                        chips: feed.chips,
                        sections: feed.sections + more.sections,
                        continuation: more.continuation
                    )
                }
            }
            homeFeed = feed
        } catch {
            homeError = error.localizedDescription
        }
        isLoadingHome = false
    }

    public func loadMoreHome() async {
        guard let cont = homeFeed?.continuation, !isLoadingHome else { return }
        isLoadingHome = true
        if let more = try? await InnerTubeClient.shared.fetchHome(continuation: cont),
           let existing = homeFeed {
            homeFeed = HomeFeed(
                chips: existing.chips,
                sections: existing.sections + more.sections,
                continuation: more.continuation
            )
        }
        isLoadingHome = false
    }

    public func loadExplore(force: Bool = false) async {
        if !force && exploreFeed != nil { return }
        isLoadingExplore = true
        if let feed = try? await InnerTubeClient.shared.fetchExplore() {
            exploreFeed = feed
        }
        isLoadingExplore = false
    }

    public func loadCharts(force: Bool = false) async {
        if !force && !chartsSections.isEmpty { return }
        isLoadingCharts = true
        if let secs = try? await InnerTubeClient.shared.fetchCharts() {
            chartsSections = secs
        }
        isLoadingCharts = false
    }

    // MARK: - Search

    public func updateSearchSuggestions(for query: String) {
        suggestionTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            searchSuggestions = []
            return
        }
        suggestionTask = Task {
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            if let suggestions = try? await InnerTubeClient.shared.searchSuggestions(query: trimmed) {
                self.searchSuggestions = suggestions
            }
        }
    }

    public func submitSearch(_ overrideQuery: String? = nil) {
        let q = (overrideQuery ?? searchQuery).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchQuery = q
        searchSuggestions = []
        library.recordSearch(q)
        if selectedSidebar != .search {
            selectSidebar(.search)
        }
        Task { await executeSearch(query: q, scope: searchScope) }
    }

    public func executeSearch(query: String, scope: SearchScopeFilter) async {
        isSearching = true
        if let results = try? await InnerTubeClient.shared.search(query: query, scope: scope) {
            searchResults = results
        }
        isSearching = false
    }

    // MARK: - Lyrics & Motion Artwork per Track

    private func loadTrackExtras(for track: Track) {
        lyricsTask?.cancel()
        canvasTask?.cancel()
        currentLyrics = nil
        currentMotionArtworkURL = nil
        isLoadingLyrics = true

        lyricsTask = Task { [weak self] in
            guard let self else { return }
            let loaded = await LyricsService.shared.fetchLyrics(for: track)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self.player.currentTrack?.id == track.id {
                    self.currentLyrics = loaded
                    self.isLoadingLyrics = false
                }
            }
        }

        if library.preferences.animatedArtworkEnabled {
            canvasTask = Task { [weak self] in
                guard let self else { return }
                let motionURL = await AppleMotionCanvasService.shared.motionArtworkURL(for: track)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if self.player.currentTrack?.id == track.id {
                        self.currentMotionArtworkURL = motionURL
                    }
                }
            }
        }
    }

    public func refreshCurrentLyrics() {
        guard let track = player.currentTrack else { return }
        lyricsTask?.cancel()
        isLoadingLyrics = true
        lyricsTask = Task {
            let loaded = await LyricsService.shared.fetchLyrics(for: track, forceRefresh: true)
            await MainActor.run {
                self.currentLyrics = loaded
                self.isLoadingLyrics = false
            }
        }
    }

    // MARK: - Spotify Free/Standard Account Actions (Ported from Convx SpotifyImportViewModel)

    public func connectSpotify(spDc: String, spKey: String?, token: SpotifyInternalToken?) {
        let initial = SpotifySession(
            spDc: spDc,
            spKey: spKey,
            accessToken: token?.accessToken,
            clientId: token?.clientId,
            expiresAtMs: token?.accessTokenExpirationTimestampMs ?? 0
        )
        library.saveSpotifySession(initial)
        spotifyError = nil
        Task {
            await refreshSpotifyLibrary(force: true)
        }
    }

    public func ensureSpotifyAuthenticated(forceRefresh: Bool = false) async throws {
        guard var session = library.spotifySession, !session.spDc.isEmpty else {
            throw SpotifyServiceError.notAuthenticated
        }
        if !forceRefresh && session.isTokenValid {
            await SpotifyService.shared.configure(accessToken: session.accessToken, clientId: session.clientId)
            return
        }
        let harvester = SpotifyTokenHarvester()
        self.spotifyHarvester = harvester
        defer { self.spotifyHarvester = nil }
        let fresh = try await harvester.harvestToken(spDc: session.spDc, spKey: session.spKey)
        session.accessToken = fresh.accessToken
        session.clientId = fresh.clientId
        session.expiresAtMs = fresh.accessTokenExpirationTimestampMs
        library.saveSpotifySession(session)
        await SpotifyService.shared.configure(accessToken: fresh.accessToken, clientId: fresh.clientId)
    }

    public func refreshSpotifyLibrary(force: Bool = false) async {
        guard isSpotifyConnected else { return }
        if !force && !spotifyPlaylists.isEmpty { return }
        isLoadingSpotify = true
        spotifyError = nil
        do {
            try await ensureSpotifyAuthenticated(forceRefresh: false)
            do {
                try await loadSpotifyCatalogData()
            } catch SpotifyServiceError.unauthorized {
                try await ensureSpotifyAuthenticated(forceRefresh: true)
                try await loadSpotifyCatalogData()
            }
        } catch {
            spotifyError = error.localizedDescription
        }
        isLoadingSpotify = false
    }

    private func loadSpotifyCatalogData() async throws {
        let profile = try await SpotifyService.shared.fetchProfile()
        if var session = library.spotifySession {
            session.accountName = profile.displayName
            session.accountAvatarURL = profile.avatarURL
            library.saveSpotifySession(session)
        }
        async let playlistsTask = SpotifyService.shared.fetchAllPlaylists()
        async let likedCountTask = SpotifyService.shared.fetchLikedSongsCount()
        async let homeTask = SpotifyService.shared.fetchHomeFeed()

        spotifyPlaylists = (try? await playlistsTask) ?? spotifyPlaylists
        spotifyLikedCount = (try? await likedCountTask) ?? spotifyLikedCount
        spotifyHomeShelves = (try? await homeTask) ?? spotifyHomeShelves
    }

    public func importSpotifyPlaylist(_ playlist: SpotifyPlaylistModel, preloadedTracks: [SpotifyTrackModel]? = nil) {
        spotifyImportTask?.cancel()
        spotifyImportProgress = SpotifyImportProgress(sourceName: playlist.name, current: 0, total: max(1, preloadedTracks?.count ?? playlist.trackCount ?? 1), matchedCount: 0, isFinished: false)

        spotifyImportTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.ensureSpotifyAuthenticated()
                let spTracks: [SpotifyTrackModel]
                if let preloadedTracks, !preloadedTracks.isEmpty {
                    spTracks = preloadedTracks
                } else if playlist.isLikedSongs {
                    spTracks = try await SpotifyService.shared.fetchAllLikedSongs()
                } else {
                    spTracks = try await SpotifyService.shared.fetchPlaylistTracks(playlistId: playlist.id).tracks
                }

                let total = spTracks.count
                guard total > 0 else {
                    self.spotifyImportProgress = nil
                    self.showToast("No tracks found in \"\(playlist.name)\"")
                    return
                }

                var matchedTracks: [Track] = []
                for (idx, spTrack) in spTracks.enumerated() {
                    if Task.isCancelled { return }
                    if let yt = await SpotifyService.shared.matchToYouTubeTrack(spTrack) {
                        matchedTracks.append(yt)
                    }
                    self.spotifyImportProgress = SpotifyImportProgress(
                        sourceName: playlist.name,
                        current: idx + 1,
                        total: total,
                        matchedCount: matchedTracks.count,
                        isFinished: false
                    )
                }

                if Task.isCancelled { return }
                let created = self.library.createPlaylist(name: playlist.name, description: "Imported from Spotify", initialTracks: matchedTracks)
                self.spotifyImportProgress = SpotifyImportProgress(
                    sourceName: created.name,
                    current: total,
                    total: total,
                    matchedCount: matchedTracks.count,
                    isFinished: true
                )
                self.showToast("Imported \(matchedTracks.count) songs into \"\(created.name)\"")
            } catch {
                if !Task.isCancelled {
                    self.spotifyError = error.localizedDescription
                    self.spotifyImportProgress = nil
                }
            }
        }
    }

    public func cancelSpotifyImport() {
        spotifyImportTask?.cancel()
        spotifyImportTask = nil
        spotifyImportProgress = nil
    }

    public func dismissSpotifyImport() {
        spotifyImportProgress = nil
    }

    public func disconnectSpotify() {
        spotifyImportTask?.cancel()
        library.clearSpotifySession()
        spotifyPlaylists = []
        spotifyHomeShelves = []
        spotifyLikedCount = 0
        spotifyError = nil
        Task {
            await SpotifyService.shared.configure(accessToken: nil, clientId: nil)
            await SpotifyWebStore.clearAllCookies()
        }
        showToast("Disconnected Spotify")
    }
}
