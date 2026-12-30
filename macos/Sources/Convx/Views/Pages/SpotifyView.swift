import SwiftUI

// MARK: - Spotify Hub View (Non-Premium Free & Premium Spotify Integration in Apple Music Liquid Glass)

public struct SpotifyHubView: View {
    @EnvironmentObject private var appState: AppState

    private let spotifyGreen = Color(red: 0.114, green: 0.725, blue: 0.329)

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                // Header
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 10) {
                            Text("Spotify")
                                .font(appState.appFont(size: 32, weight: .bold))
                            Text("FREE & PREMIUM")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .tracking(0.8)
                                .foregroundStyle(spotifyGreen)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(spotifyGreen.opacity(0.14), in: Capsule())
                        }
                        Text("Connect your non-premium Spotify account to browse playlists, Liked Songs & Daily Mixes — played ad-free via YouTube Music.")
                            .font(appState.appFont(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()

                    if appState.isSpotifyConnected {
                        HStack(spacing: 10) {
                            Button {
                                Task { await appState.refreshSpotifyLibrary(force: true) }
                            } label: {
                                if appState.isLoadingSpotify {
                                    ProgressView().controlSize(.small).frame(width: 30, height: 30)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 13, weight: .semibold))
                                        .frame(width: 30, height: 30)
                                }
                            }
                            .buttonStyle(.plain)
                            .convxGlass(in: Circle(), style: appState.library.preferences.glassStyle, interactive: true)
                            .help("Refresh Spotify")

                            Button("Disconnect") {
                                appState.disconnectSpotify()
                            }
                            .buttonStyle(.plain)
                            .font(appState.appFont(size: 12.5, weight: .semibold))
                            .foregroundStyle(.red)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle, interactive: true)
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 16)

                // Active Import Progress Banner
                if let progress = appState.spotifyImportProgress {
                    HStack(spacing: 14) {
                        Image(systemName: progress.isFinished ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(spotifyGreen)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(progress.isFinished ? "Imported \"\(progress.sourceName)\"" : "Importing \"\(progress.sourceName)\"...")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                Spacer()
                                Text("\(progress.matchedCount)/\(progress.total) matched")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: progress.fraction)
                                .tint(spotifyGreen)
                        }
                        if progress.isFinished {
                            Button("Done") { appState.dismissSpotifyImport() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .tint(spotifyGreen)
                        } else {
                            Button("Cancel") { appState.cancelSpotifyImport() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    .padding(14)
                    .convxGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous), style: appState.library.preferences.glassStyle)
                    .padding(.horizontal, 28)
                }

                if let err = appState.spotifyError {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(err).font(.subheadline)
                        Spacer()
                        Button("Reconnect") { appState.showSpotifyLoginSheet = true }
                            .buttonStyle(.borderedProminent)
                            .tint(spotifyGreen)
                    }
                    .padding(14)
                    .convxGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous), style: appState.library.preferences.glassStyle)
                    .padding(.horizontal, 28)
                }

                if !appState.isSpotifyConnected {
                    // Connect Onboarding Card
                    VStack(spacing: 18) {
                        Image(systemName: "waveform.circle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(spotifyGreen)

                        Text("Connect Your Spotify Account")
                            .font(appState.appFont(size: 24, weight: .bold))

                        Text("Works with free (non-premium) Spotify accounts — no Spotify Premium or API keys needed. Access your Liked Songs, Playlists, Daily Mixes, and Discover Weekly, import them to Convx, and stream every track ad-free.")
                            .font(appState.appFont(size: 14))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 500)

                        Button {
                            appState.showSpotifyLoginSheet = true
                        } label: {
                            Label("Connect Spotify Account", systemImage: "link.circle.fill")
                                .font(appState.appFont(size: 14.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 24)
                                .padding(.vertical, 11)
                                .background(spotifyGreen, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(40)
                    .convxGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), style: appState.library.preferences.glassStyle)
                    .padding(.horizontal, 28)
                } else {
                    // Connected Account + Liked Songs Hero Card
                    HStack(spacing: 16) {
                        // Profile Pill
                        HStack(spacing: 12) {
                            CachedArtworkView(
                                url: appState.library.spotifySession?.accountAvatarURL.flatMap(URL.init),
                                cornerRadius: 22,
                                isCircular: true,
                                placeholderSymbol: "person.fill"
                            )
                            .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(appState.library.spotifySession?.accountName ?? "Spotify Account")
                                    .font(appState.appFont(size: 16, weight: .bold))
                                Text("Connected • Ad-Free Playback Ready")
                                    .font(.caption)
                                    .foregroundStyle(spotifyGreen)
                            }
                            Spacer()
                        }
                        .padding(16)
                        .convxGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), style: appState.library.preferences.glassStyle)

                        // Liked Songs Hero Action Card
                        let likedPlaylist = SpotifyPlaylistModel(
                            id: "__LIKED_SONGS__",
                            name: "Spotify Liked Songs",
                            description: "Your saved tracks from Spotify",
                            ownerName: appState.library.spotifySession?.accountName,
                            trackCount: appState.spotifyLikedCount,
                            artworkURL: nil,
                            isLikedSongs: true
                        )
                        HStack(spacing: 14) {
                            ZStack {
                                LinearGradient(colors: [.indigo, .purple, spotifyGreen.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 22))
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Liked Songs")
                                    .font(appState.appFont(size: 16, weight: .bold))
                                Text("\(appState.spotifyLikedCount) songs on Spotify")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Open") {
                                appState.navPath.append(DetailRoute.spotifyPlaylist(likedPlaylist))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("Import") {
                                appState.importSpotifyPlaylist(likedPlaylist)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(spotifyGreen)
                        }
                        .padding(16)
                        .convxGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous), style: appState.library.preferences.glassStyle)
                    }
                    .padding(.horizontal, 28)

                    // Your Spotify Playlists Grid
                    if !appState.spotifyPlaylists.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            SectionHeaderView(title: "Your Spotify Playlists", strapline: "\(appState.spotifyPlaylists.count) PLAYLISTS")
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 168, maximum: 200), spacing: 18)], spacing: 22) {
                                ForEach(appState.spotifyPlaylists) { pl in
                                    SpotifyPlaylistCard(playlist: pl) {
                                        appState.navPath.append(DetailRoute.spotifyPlaylist(pl))
                                    } onImport: {
                                        appState.importSpotifyPlaylist(pl)
                                    }
                                }
                            }
                            .padding(.horizontal, 28)
                        }
                    }

                    // Spotify Home Feed Shelves (Daily Mixes, Discover Weekly, Made For You!)
                    ForEach(appState.spotifyHomeShelves) { shelf in
                        VStack(alignment: .leading, spacing: 12) {
                            SectionHeaderView(title: shelf.title, strapline: "SPOTIFY FOR YOU")
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 16) {
                                    ForEach(shelf.items) { item in
                                        SpotifyHomeCard(item: item) {
                                            if item.kind == .playlist {
                                                let pl = SpotifyPlaylistModel(
                                                    id: item.spotifyId,
                                                    name: item.title,
                                                    artworkURL: item.artworkURL
                                                )
                                                appState.navPath.append(DetailRoute.spotifyPlaylist(pl))
                                            } else {
                                                appState.submitSearch(item.title)
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 28)
                            }
                        }
                    }
                }
            }
            .padding(.bottom, 120)
        }
        .task {
            if appState.isSpotifyConnected && appState.spotifyPlaylists.isEmpty {
                await appState.refreshSpotifyLibrary(force: false)
            }
        }
    }
}

private struct SpotifyPlaylistCard: View {
    @EnvironmentObject private var appState: AppState
    let playlist: SpotifyPlaylistModel
    let onOpen: () -> Void
    let onImport: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                CachedArtworkView(
                    url: playlist.artworkURL.flatMap(URL.init),
                    cornerRadius: 12,
                    placeholderSymbol: "music.note.list"
                )
                .frame(width: 170, height: 170)
                .shadow(color: .black.opacity(isHovered ? 0.28 : 0.14), radius: isHovered ? 14 : 6, y: 4)

                if isHovered {
                    Button {
                        onImport()
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 26))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color(red: 0.114, green: 0.725, blue: 0.329))
                            .shadow(radius: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(10)
                    .help("Import to Convx Library")
                }
            }
            .scaleEffect(isHovered ? 1.015 : 1.0)
            .animation(.easeOut(duration: 0.15), value: isHovered)

            Text(playlist.name)
                .font(appState.appFont(size: 13.5, weight: .semibold))
                .lineLimit(1)
            Text([playlist.ownerName, playlist.trackCount.map { "\($0) songs" }].compactMap { $0 }.joined(separator: " • "))
                .font(appState.appFont(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 170, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onOpen)
        .contextMenu {
            Button("Open Playlist", action: onOpen)
            Button("Import to Convx Library", action: onImport)
        }
    }
}

private struct SpotifyHomeCard: View {
    @EnvironmentObject private var appState: AppState
    let item: SpotifyHomeItem
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: item.kind == .artist ? .center : .leading, spacing: 8) {
            CachedArtworkView(
                url: item.artworkURL.flatMap(URL.init),
                cornerRadius: 12,
                isCircular: item.kind == .artist,
                placeholderSymbol: item.kind == .artist ? "music.mic" : "music.note"
            )
            .frame(width: 162, height: 162)
            .shadow(color: .black.opacity(isHovered ? 0.25 : 0.12), radius: isHovered ? 12 : 6, y: 4)
            .scaleEffect(isHovered ? 1.015 : 1.0)
            .animation(.easeOut(duration: 0.15), value: isHovered)

            Text(item.title)
                .font(appState.appFont(size: 13.5, weight: .semibold))
                .lineLimit(1)
            Text(item.kind.rawValue.capitalized)
                .font(appState.appFont(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .frame(width: 162, alignment: item.kind == .artist ? .center : .leading)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onTap)
    }
}

// MARK: - Spotify Playlist / Liked Songs Detail (Play Any Track Ad-Free or Import!)

public struct SpotifyPlaylistDetailView: View {
    @EnvironmentObject private var appState: AppState
    let playlist: SpotifyPlaylistModel

    @State private var tracks: [SpotifyTrackModel] = []
    @State private var resolvedTitle: String = ""
    @State private var resolvedArtwork: String?
    @State private var isLoading = true
    @State private var matchingTrackId: String?
    @State private var errorMessage: String?

    private let spotifyGreen = Color(red: 0.114, green: 0.725, blue: 0.329)

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .bottom, spacing: 26) {
                    if playlist.isLikedSongs {
                        ZStack {
                            LinearGradient(colors: [.indigo, .purple, spotifyGreen], startPoint: .topLeading, endPoint: .bottomTrailing)
                            Image(systemName: "heart.fill")
                                .font(.system(size: 64))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 210, height: 210)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
                    } else {
                        CachedArtworkView(
                            url: (resolvedArtwork ?? playlist.artworkURL).flatMap(URL.init),
                            cornerRadius: 16,
                            placeholderSymbol: "music.note.list"
                        )
                        .frame(width: 210, height: 210)
                        .shadow(color: .black.opacity(0.24), radius: 18, y: 8)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("SPOTIFY PLAYLIST • AD-FREE PLAYBACK")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.9)
                            .foregroundStyle(spotifyGreen)
                        Text(resolvedTitle.isEmpty ? playlist.name : resolvedTitle)
                            .font(appState.appFont(size: 28, weight: .bold))
                            .lineLimit(2)
                        Text("\(tracks.count) tracks" + (playlist.ownerName.map { " • \($0)" } ?? ""))
                            .font(appState.appFont(size: 13.5))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 10)
                        HStack(spacing: 12) {
                            Button {
                                playAll(shuffled: false)
                            } label: {
                                Label("Play Ad-Free", systemImage: "play.fill")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 18)
                                    .frame(height: 34)
                                    .background(appState.effectiveAccentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(tracks.isEmpty)

                            Button {
                                playAll(shuffled: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                                    .font(appState.appFont(size: 13.5, weight: .semibold))
                                    .foregroundStyle(appState.effectiveAccentColor)
                                    .padding(.horizontal, 16)
                                    .frame(height: 34)
                                    .convxGlass(in: RoundedRectangle(cornerRadius: 8, style: .continuous), style: appState.library.preferences.glassStyle, interactive: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(tracks.isEmpty)

                            Button {
                                appState.importSpotifyPlaylist(playlist, preloadedTracks: tracks)
                            } label: {
                                Label("Import to Library", systemImage: "square.and.arrow.down")
                                    .font(appState.appFont(size: 13, weight: .semibold))
                                    .foregroundStyle(spotifyGreen)
                                    .padding(.horizontal, 14)
                                    .frame(height: 34)
                                    .convxGlass(in: Capsule(), style: appState.library.preferences.glassStyle, interactive: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(tracks.isEmpty)
                        }
                    }
                    Spacer()
                }
                .padding(.horizontal, 28)
                .padding(.top, 20)

                Divider().padding(.horizontal, 28)

                if isLoading {
                    ProgressView("Loading Spotify tracks...")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                } else if let err = errorMessage {
                    ContentUnavailableView("Could Not Load Playlist", systemImage: "exclamationmark.triangle", description: Text(err))
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, spTrack in
                            HStack(spacing: 12) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 12.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28)

                                CachedArtworkView(url: spTrack.artworkURL.flatMap(URL.init), cornerRadius: 6)
                                    .frame(width: 40, height: 40)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(spTrack.title)
                                        .font(appState.appFont(size: 13.5, weight: .medium))
                                        .lineLimit(1)
                                    Text(spTrack.artistDisplay)
                                        .font(appState.appFont(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if let alb = spTrack.albumName {
                                    Text(alb)
                                        .font(appState.appFont(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .frame(maxWidth: 200, alignment: .leading)
                                }

                                if matchingTrackId == spTrack.id {
                                    ProgressView().controlSize(.mini).frame(width: 24)
                                } else {
                                    Text(spTrack.durationFormatted)
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 42, alignment: .trailing)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(idx % 2 == 1 ? Color.primary.opacity(0.028) : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                playSingle(spTrack, contextList: tracks, index: idx)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 120)
        }
        .task(id: playlist.id) {
            isLoading = true
            errorMessage = nil
            do {
                try await appState.ensureSpotifyAuthenticated()
                if playlist.isLikedSongs {
                    tracks = try await SpotifyService.shared.fetchAllLikedSongs()
                    resolvedTitle = "Spotify Liked Songs"
                } else {
                    let res = try await SpotifyService.shared.fetchPlaylistTracks(playlistId: playlist.id)
                    tracks = res.tracks
                    resolvedTitle = res.name ?? playlist.name
                    resolvedArtwork = res.artworkURL ?? playlist.artworkURL
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func playSingle(_ spTrack: SpotifyTrackModel, contextList: [SpotifyTrackModel], index: Int) {
        matchingTrackId = spTrack.id
        Task {
            defer { Task { @MainActor in matchingTrackId = nil } }
            if let matched = await SpotifyService.shared.matchToYouTubeTrack(spTrack) {
                appState.player.play(track: matched, startRadioIfSingle: false)
                // Quietly queue the next 8 tracks from this Spotify playlist in the background!
                let upcoming = Array(contextList.dropFirst(index + 1).prefix(8))
                for nextSp in upcoming {
                    if let nextYt = await SpotifyService.shared.matchToYouTubeTrack(nextSp) {
                        appState.player.addToQueue(nextYt)
                    }
                }
            } else {
                appState.showToast("Could not find an audio match for \"\(spTrack.title)\"")
            }
        }
    }

    private func playAll(shuffled: Bool) {
        let ordered = shuffled ? tracks.shuffled() : tracks
        guard let first = ordered.first else { return }
        playSingle(first, contextList: ordered, index: 0)
    }
}
