import SwiftUI
import AppKit

// MARK: - Main macOS 26 Music.app Liquid Glass Window Shell

public struct MainWindowView: View {
    @EnvironmentObject private var appState: AppState
    @FocusState private var searchFocused: Bool

    public var body: some View {
        ZStack {
            // Core macOS 26 NavigationSplitView (Native Floating Liquid Glass Sidebar!)
            NavigationSplitView {
                sidebarContent
                    .navigationSplitViewColumnWidth(min: 215, ideal: 242, max: 295)
            } detail: {
                ZStack(alignment: .bottom) {
                    HStack(spacing: 0) {
                        NavigationStack(path: $appState.navPath) {
                            rootDetailPage
                                .navigationDestination(for: DetailRoute.self) { route in
                                    detailDestination(for: route)
                                }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(mainBackgroundColor)

                        // Exact macOS Music.app Right-Hand Inspector Drawer (Lyrics & Playing Next)
                        if appState.showInspector {
                            RightInspectorView()
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }

                    // Signature macOS 26 Tahoe Floating Liquid Glass Bottom Player Pill!
                    FloatingPlayerBarView()

                    // Playback Error Banner (isolated leaf observer so MainWindowView never redraws on playback updates)
                    PlaybackErrorOverlay()

                    // Subtle Toast Banner
                    if let msg = appState.toastMessage {
                        Text(msg)
                            .font(appState.appFont(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle)
                            .padding(.bottom, 94)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .navigationSplitViewStyle(.balanced)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    if !appState.navPath.isEmpty {
                        Button {
                            appState.navPath.removeLast()
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .help("Back")
                    }
                }
            }

            // Full-Screen Apple Music / Convx Mesh Gradient Player & Flow Lyrics Overlay
            if appState.showFullScreenPlayer {
                FullScreenPlayerView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(50)
            }
        }
        .tint(appState.effectiveAccentColor)
        .preferredColorScheme(appState.library.preferences.appearance.colorScheme)
        .sheet(isPresented: $appState.showLoginSheet) {
            YouTubeLoginSheet { cookie, visitorData, dataSyncId in
                Task {
                    await appState.library.connectYouTubeAccount(cookie: cookie, visitorData: visitorData, dataSyncId: dataSyncId)
                    await appState.loadHome(force: true)
                    appState.showToast("Signed in to YouTube Music")
                }
            }
        }
        .sheet(isPresented: $appState.showSpotifyLoginSheet) {
            SpotifyLoginSheet { spDc, spKey, token in
                appState.connectSpotify(spDc: spDc, spKey: spKey, token: token)
                appState.showToast("Connected Spotify Account")
            }
        }
        .alert("New Playlist", isPresented: $appState.showNewPlaylistAlert) {
            TextField("Playlist Name", text: $appState.newPlaylistName)
            Button("Create") {
                let name = appState.newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    let pl = appState.library.createPlaylist(name: name)
                    appState.newPlaylistName = ""
                    appState.selectSidebar(.localPlaylist(pl.id))
                }
            }
            Button("Cancel", role: .cancel) { appState.newPlaylistName = "" }
        }
        .onReceive(NotificationCenter.default.publisher(for: .convxFocusSearch)) { _ in
            appState.selectSidebar(.search)
            searchFocused = true
        }
    }

    private var mainBackgroundColor: Color {
        if appState.library.preferences.appearance == .pureBlack {
            return .black
        }
        return Color(nsColor: .windowBackgroundColor)
    }

    // MARK: - macOS 26 Music.app Liquid Glass Sidebar

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            // Convx / Apple Music Header Brand + Inline Glass Search Field (Exact Music.app Top Left!)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("convx")
                        .font(ConvxFonts.wordmarkFont(size: 19, useChillax: appState.library.preferences.useChillaxWordmark))
                        .foregroundStyle(appState.effectiveAccentColor)
                    Text("MUSIC")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .tracking(1.4)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 4)

                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $appState.searchQuery)
                        .textFieldStyle(.plain)
                        .font(appState.appFont(size: 13))
                        .focused($searchFocused)
                        .onSubmit { appState.submitSearch() }
                        .onChange(of: appState.searchQuery) { _, newVal in
                            appState.updateSearchSuggestions(for: newVal)
                            if !newVal.isEmpty && appState.selectedSidebar != .search {
                                appState.selectSidebar(.search)
                            }
                        }
                    if !appState.searchQuery.isEmpty {
                        Button {
                            appState.searchQuery = ""
                            appState.searchResults = nil
                            appState.searchSuggestions = []
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .padding(.horizontal, 12)
            }
            .padding(.bottom, 8)

            // Main Sidebar List (Exact macOS Music.app Sections & Icons!)
            List(selection: Binding(
                get: { appState.selectedSidebar },
                set: { if let dest = $0 { appState.selectSidebar(dest) } }
            )) {
                Section("Discover") {
                    sidebarRow("Home", icon: "house", tag: .home)
                    sidebarRow("New", icon: "square.grid.2x2", tag: .explore)
                    sidebarRow("Charts", icon: "chart.line.uptrend.xyaxis", tag: .charts)
                    sidebarRow("Radio", icon: "dot.radiowaves.left.and.right", tag: .radio)
                    HStack {
                        Label {
                            Text("Spotify")
                                .font(appState.appFont(size: 13.5, weight: .medium))
                        } icon: {
                            Image(systemName: "waveform.circle.fill")
                                .foregroundStyle(Color(red: 0.114, green: 0.725, blue: 0.329))
                        }
                        Spacer()
                        if appState.isSpotifyConnected {
                            Circle()
                                .fill(Color(red: 0.114, green: 0.725, blue: 0.329))
                                .frame(width: 7, height: 7)
                        }
                    }
                    .tag(SidebarDestination.spotify)
                }

                Section("Library") {
                    sidebarRow("Recently Added", icon: "clock", tag: .recentlyAdded)
                    sidebarRow("Artists", icon: "music.mic", tag: .artists)
                    sidebarRow("Albums", icon: "square.stack", tag: .albums)
                    sidebarRow("Songs", icon: "music.note", tag: .songs)
                    sidebarRow("Favorites", icon: "heart", tag: .favorites)
                    sidebarRow("Downloaded", icon: "arrow.down.circle", tag: .downloaded)
                    sidebarRow("Local Music", icon: "desktopcomputer", tag: .localMusic)
                    sidebarRow("History & Stats", icon: "clock.arrow.circlepath", tag: .history)
                }

                Section {
                    ForEach(appState.library.localPlaylists) { pl in
                        sidebarRow(pl.name, icon: "music.note.list", tag: .localPlaylist(pl.id))
                    }
                    ForEach(appState.library.syncedYouTubePlaylists) { pl in
                        sidebarRow(pl.title, icon: "cloud", tag: .remotePlaylist(pl))
                    }
                } header: {
                    HStack {
                        Text("Playlists")
                        Spacer()
                        Button {
                            appState.newPlaylistName = ""
                            appState.showNewPlaylistAlert = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("New Playlist")
                    }
                }
            }
            .listStyle(.sidebar)

            Divider().opacity(0.35)

            // Bottom Account & Settings Footer (macOS Music.app Account Pill)
            HStack(spacing: 10) {
                Button {
                    appState.showLoginSheet = true
                } label: {
                    HStack(spacing: 8) {
                        if let acct = appState.library.account {
                            CachedArtworkView(url: acct.avatarURL.flatMap(URL.init), cornerRadius: 13, isCircular: true, placeholderSymbol: "person.fill")
                                .frame(width: 26, height: 26)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(acct.name)
                                    .font(appState.appFont(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                Text("YT Music Synced")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Image(systemName: "person.crop.circle")
                                .font(.system(size: 20))
                                .foregroundStyle(appState.effectiveAccentColor)
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Sign In")
                                    .font(appState.appFont(size: 12, weight: .semibold))
                                Text("YouTube Music")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Settings (⌘,)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func sidebarRow(_ title: String, icon: String, tag: SidebarDestination) -> some View {
        Label {
            Text(title)
                .font(appState.appFont(size: 13.5, weight: .medium))
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(appState.effectiveAccentColor)
        }
        .tag(tag)
    }

    // MARK: - Root Pages & Detail Routes

    @ViewBuilder
    private var rootDetailPage: some View {
        switch appState.selectedSidebar ?? .home {
        case .home:
            HomeView()
        case .explore:
            ExploreNewView()
        case .charts:
            ChartsView()
        case .radio:
            RadioView()
        case .spotify:
            SpotifyHubView()
        case .search:
            SearchView()
        case .recentlyAdded:
            LibraryTrackListView(
                title: "Recently Added",
                subtitle: "Your latest songs across YouTube Music & Local files",
                symbol: "clock",
                tracks: appState.library.recentlyAddedTracks,
                emptyHint: "Songs you play, favorite, download, or import locally appear here."
            )
        case .artists:
            LibraryArtistsListView()
        case .albums:
            LibraryAlbumsGridView()
        case .songs:
            LibraryTrackListView(
                title: "Songs",
                subtitle: "All tracks in your Convx Library",
                symbol: "music.note",
                tracks: appState.library.allLibraryTracks,
                emptyHint: "Play or save songs to build your library."
            )
        case .favorites:
            LibraryTrackListView(
                title: "Favorites",
                subtitle: appState.library.account != nil ? "Synced with YouTube Music Liked Songs" : "Your Favorited Songs",
                symbol: "heart",
                tracks: appState.library.likedTracks,
                emptyHint: "Click the heart icon on any song to save it to Favorites."
            )
        case .downloaded:
            LibraryTrackListView(
                title: "Downloaded",
                subtitle: "Ad-free offline audio saved on your Mac",
                symbol: "arrow.down.circle",
                tracks: appState.library.downloadedTracks,
                emptyHint: "Right-click any song or open an album and choose Download Offline."
            )
        case .localMusic:
            LocalMusicLibraryView()
        case .history:
            HistoryAndStatsView()
        case .localPlaylist(let id):
            LocalPlaylistDetailView(playlistId: id)
        case .remotePlaylist(let playlist):
            RemotePlaylistDetailView(playlist: playlist)
        }
    }

    @ViewBuilder
    private func detailDestination(for route: DetailRoute) -> some View {
        switch route {
        case .album(let album):
            AlbumDetailView(album: album)
        case .artist(let artist):
            ArtistDetailView(artist: artist)
        case .playlist(let playlist):
            RemotePlaylistDetailView(playlist: playlist)
        case .mood(let mood):
            MoodBrowseDetailView(mood: mood)
        case .localPlaylist(let id):
            LocalPlaylistDetailView(playlistId: id)
        case .spotifyPlaylist(let pl):
            SpotifyPlaylistDetailView(playlist: pl)
        }
    }
}

public extension Notification.Name {
    static let convxFocusSearch = Notification.Name("convxFocusSearch")
}

private struct PlaybackErrorOverlay: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var player = AudioPlayerManager.shared

    var body: some View {
        if let err = player.errorMessage {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(err)
                    .font(appState.appFont(size: 12, weight: .medium))
                    .lineLimit(2)
                if let cur = player.currentTrack {
                    Button("Retry") {
                        player.play(track: cur)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(appState.effectiveAccentColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle)
            .padding(.bottom, 94)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
