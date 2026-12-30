import SwiftUI

// MARK: - Section Header (Apple Music macOS Style)

public struct SectionHeaderView: View {
    @EnvironmentObject private var appState: AppState
    let title: String
    let strapline: String?
    let showChevron: Bool
    let action: (() -> Void)?

    public init(title: String, strapline: String? = nil, showChevron: Bool = false, action: (() -> Void)? = nil) {
        self.title = title
        self.strapline = strapline
        self.showChevron = showChevron
        self.action = action
    }

    public var body: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 2) {
                if let strapline, !strapline.isEmpty {
                    Text(strapline.uppercased())
                        .font(appState.appFont(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .tracking(0.6)
                }
                if let action {
                    Button(action: action) {
                        HStack(spacing: 4) {
                            Text(title)
                                .font(appState.appFont(size: 20, weight: .bold))
                                .foregroundStyle(.primary)
                            if showChevron {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(title)
                        .font(appState.appFont(size: 20, weight: .bold))
                        .foregroundStyle(.primary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 28)
    }
}

// MARK: - Apple Music Standard Card (Album / Playlist / Song / Artist)

public struct MusicCardView: View {
    @EnvironmentObject private var appState: AppState
    let item: BrowseCardItem
    let size: CGFloat

    @State private var isHovered = false

    public init(item: BrowseCardItem, size: CGFloat = 172) {
        self.item = item
        self.size = size
    }

    public var body: some View {
        VStack(alignment: item.isCircular ? .center : .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                CachedArtworkView(
                    url: item.artworkURL,
                    cornerRadius: 10,
                    isCircular: item.isCircular,
                    placeholderSymbol: item.isCircular ? "music.mic" : "music.note",
                    maxPixelSize: Int(size * 2)
                )
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.16), radius: 7, y: 3)
                .overlay {
                    if isHovered && !item.isCircular {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(0.18))
                    }
                }

                if isHovered && !item.isCircular {
                    HStack {
                        Button {
                            quickPlay()
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(appState.effectiveAccentColor, in: Circle())
                                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(10)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .scaleEffect(isHovered ? 1.015 : 1.0)
            .animation(.easeOut(duration: 0.16), value: isHovered)

            VStack(alignment: item.isCircular ? .center : .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(item.title)
                        .font(appState.appFont(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if item.isExplicit {
                        ExplicitBadge()
                    }
                }
                Text(item.subtitle)
                    .font(appState.appFont(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: size, alignment: item.isCircular ? .center : .leading)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { appState.open(item) }
        .contextMenu {
            CardContextMenu(item: item)
        }
    }

    private func quickPlay() {
        switch item {
        case .song(let track):
            appState.player.play(track: track)
        case .album(let album):
            Task {
                if let detail = try? await InnerTubeClient.shared.fetchAlbum(browseId: album.browseId), !detail.tracks.isEmpty {
                    appState.player.playQueue(detail.tracks)
                }
            }
        case .playlist(let playlist):
            Task {
                if let detail = try? await InnerTubeClient.shared.fetchPlaylist(browseId: playlist.browseId), !detail.tracks.isEmpty {
                    appState.player.playQueue(detail.tracks)
                }
            }
        case .artist(let artist):
            Task {
                if let detail = try? await InnerTubeClient.shared.fetchArtist(browseId: artist.browseId), !detail.topSongs.isEmpty {
                    appState.player.playQueue(detail.topSongs)
                }
            }
        }
    }
}

// MARK: - Convx Signature Hero Card (Top Picks for You — matches Convx Poster & Apple Music Home)

public struct ConvxHeroCardView: View {
    @EnvironmentObject private var appState: AppState
    let item: BrowseCardItem
    @State private var isHovered = false

    public var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedArtworkView(
                url: item.artworkURL,
                cornerRadius: 16,
                isCircular: false,
                maxPixelSize: 540
            )
            .frame(width: 248, height: 300)

            // Frosted gradient bottom scrim (matching Convx banner!)
            LinearGradient(
                colors: [.clear, .black.opacity(0.25), .black.opacity(0.78)],
                startPoint: .center,
                endPoint: .bottom
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(appState.appFont(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(item.subtitle)
                        .font(appState.appFont(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 32))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, appState.effectiveAccentColor)
                    .opacity(isHovered ? 1.0 : 0.88)
                    .scaleEffect(isHovered ? 1.08 : 1.0)
            }
            .padding(14)
        }
        .frame(width: 248, height: 300)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(isHovered ? 0.34 : 0.18), radius: isHovered ? 18 : 10, y: 6)
        .scaleEffect(isHovered ? 1.018 : 1.0)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: isHovered)
        .onHover { isHovered = $0 }
        .onTapGesture { appState.open(item) }
        .contextMenu { CardContextMenu(item: item) }
    }
}

// MARK: - Apple Music Track Row (List / Album / Playlist / Search)

public struct TrackRowView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var downloads = DownloadManager.shared

    let track: Track
    let indexNumber: Int?
    let showArtwork: Bool
    let showAlbumColumn: Bool
    let isStriped: Bool
    let onPlay: () -> Void
    let onRemoveFromPlaylist: (() -> Void)?

    @State private var isHovered = false

    public init(
        track: Track,
        indexNumber: Int? = nil,
        showArtwork: Bool = true,
        showAlbumColumn: Bool = true,
        isStriped: Bool = false,
        onPlay: @escaping () -> Void,
        onRemoveFromPlaylist: (() -> Void)? = nil
    ) {
        self.track = track
        self.indexNumber = indexNumber
        self.showArtwork = showArtwork
        self.showAlbumColumn = showAlbumColumn
        self.isStriped = isStriped
        self.onPlay = onPlay
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
    }

    private var isCurrentTrack: Bool {
        player.currentTrack?.id == track.id
    }

    public var body: some View {
        HStack(spacing: 12) {
            // Leading slot: Artwork or Track Number with Hover Play / Live Equalizer Bars
            if showArtwork {
                ZStack {
                    CachedArtworkView(url: track.thumbnailSmallURL, cornerRadius: 6, maxPixelSize: 120)
                        .frame(width: 42, height: 42)
                    if isHovered || isCurrentTrack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 42, height: 42)
                        if isCurrentTrack && player.isPlaying && !isHovered {
                            AnimatedNowPlayingBars(color: .white)
                        } else {
                            Image(systemName: isCurrentTrack && player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .onTapGesture {
                    if isCurrentTrack { player.togglePlayPause() } else { onPlay() }
                }
            } else if let idx = indexNumber {
                ZStack {
                    if isHovered {
                        Image(systemName: isCurrentTrack && player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(appState.effectiveAccentColor)
                    } else if isCurrentTrack && player.isPlaying {
                        AnimatedNowPlayingBars(color: appState.effectiveAccentColor)
                    } else {
                        Text("\(idx)")
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(isCurrentTrack ? appState.effectiveAccentColor : .secondary)
                    }
                }
                .frame(width: 28, alignment: .center)
            }

            // Title & Artist
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(track.title)
                        .font(appState.appFont(size: 13.5, weight: isCurrentTrack ? .semibold : .medium))
                        .foregroundStyle(isCurrentTrack ? appState.effectiveAccentColor : .primary)
                        .lineLimit(1)
                    if track.isExplicit {
                        ExplicitBadge()
                    }
                }
                if let firstArtist = track.artists.first, let browseId = firstArtist.browseId {
                    Button {
                        appState.openArtist(browseId: browseId, name: firstArtist.name)
                    } label: {
                        Text(track.artistDisplay)
                            .font(appState.appFont(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(track.artistDisplay)
                        .font(appState.appFont(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            // Optional Album Column (Apple Music Table feel)
            if showAlbumColumn, let album = track.album {
                Button {
                    appState.openAlbum(AlbumItem(browseId: album.browseId, playlistId: nil, title: album.name, artists: track.artists, year: nil, thumbnailURL: track.thumbnailURL, isExplicit: track.isExplicit))
                } label: {
                    Text(album.name)
                        .font(appState.appFont(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: 210, alignment: .leading)
            }

            // Trailing Controls: Download status, Like heart, Duration, Menu
            HStack(spacing: 10) {
                if let progress = downloads.activeProgress[track.id] {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.mini)
                        .frame(width: 16, height: 16)
                } else if downloads.isDownloaded(track.id) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .help("Downloaded for offline playback")
                }

                let liked = appState.library.isLiked(track.id)
                Button {
                    appState.library.toggleLike(track)
                } label: {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 13))
                        .foregroundStyle(liked ? appState.effectiveAccentColor : .secondary)
                        .opacity(liked || isHovered ? 1 : 0)
                }
                .buttonStyle(.plain)

                Text(track.durationFormatted)
                    .font(.system(size: 12, weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)

                Menu {
                    TrackContextMenu(track: track, onRemoveFromPlaylist: onRemoveFromPlaylist)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .opacity(isHovered ? 1 : 0.35)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isHovered
                    ? Color.primary.opacity(0.07)
                    : (isStriped ? Color.primary.opacity(0.028) : Color.clear)
                )
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { onPlay() }
        .onTapGesture(count: 1) {
            if !showArtwork { onPlay() }
        }
        .contextMenu {
            TrackContextMenu(track: track, onRemoveFromPlaylist: onRemoveFromPlaylist)
        }
    }
}

// MARK: - Context Menus

public struct TrackContextMenu: View {
    @EnvironmentObject private var appState: AppState
    let track: Track
    let onRemoveFromPlaylist: (() -> Void)?

    public init(track: Track, onRemoveFromPlaylist: (() -> Void)? = nil) {
        self.track = track
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
    }

    public var body: some View {
        Button { appState.player.play(track: track) } label: {
            Label("Play Now", systemImage: "play.fill")
        }
        Button {
            appState.player.playNext(track)
            appState.showToast("Playing Next: \(track.title)")
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            appState.player.addToQueue(track)
            appState.showToast("Added to Queue")
        } label: {
            Label("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        if !track.isLocal {
            Button {
                appState.player.play(track: track, startRadioIfSingle: true)
                appState.showToast("Started Radio Station")
            } label: {
                Label("Start Radio Station", systemImage: "dot.radiowaves.left.and.right")
            }
        }
        Divider()
        Button {
            appState.library.toggleLike(track)
        } label: {
            let liked = appState.library.isLiked(track.id)
            Label(liked ? "Remove from Favorites" : "Favorite", systemImage: liked ? "heart.slash" : "heart")
        }
        Menu {
            Button {
                let pl = appState.library.createPlaylist(name: "New Playlist", initialTracks: [track])
                appState.showToast("Created \"\(pl.name)\"")
            } label: {
                Label("New Playlist...", systemImage: "plus")
            }
            if !appState.library.localPlaylists.isEmpty {
                Divider()
                ForEach(appState.library.localPlaylists) { pl in
                    Button(pl.name) {
                        appState.library.addTrack(track, toPlaylistId: pl.id)
                        appState.showToast("Added to \(pl.name)")
                    }
                }
            }
        } label: {
            Label("Add to Playlist", systemImage: "music.note.list")
        }
        if !track.isLocal {
            if DownloadManager.shared.isDownloaded(track.id) {
                Button(role: .destructive) {
                    DownloadManager.shared.deleteDownload(for: track.id)
                    appState.showToast("Removed Offline Download")
                } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            } else {
                Button {
                    appState.library.registerTrack(track)
                    DownloadManager.shared.download(track, quality: appState.library.preferences.audioQuality) { _ in
                        appState.showToast("Downloaded \"\(track.title)\"")
                    }
                    appState.showToast("Downloading...")
                } label: {
                    Label("Download Offline", systemImage: "arrow.down.circle")
                }
            }
        }
        if let firstArtist = track.artists.first, let browseId = firstArtist.browseId {
            Divider()
            Button {
                appState.openArtist(browseId: browseId, name: firstArtist.name)
            } label: {
                Label("Go to Artist", systemImage: "music.mic")
            }
        }
        if let album = track.album, !album.browseId.hasPrefix("local_album:") {
            Button {
                appState.openAlbum(AlbumItem(browseId: album.browseId, playlistId: nil, title: album.name, artists: track.artists, year: nil, thumbnailURL: track.thumbnailURL, isExplicit: track.isExplicit))
            } label: {
                Label("Go to Album", systemImage: "square.stack")
            }
        }
        if let onRemoveFromPlaylist {
            Divider()
            Button(role: .destructive, action: onRemoveFromPlaylist) {
                Label("Remove from Playlist", systemImage: "minus.circle")
            }
        }
    }
}

public struct CardContextMenu: View {
    @EnvironmentObject private var appState: AppState
    let item: BrowseCardItem

    public var body: some View {
        switch item {
        case .song(let track):
            TrackContextMenu(track: track)
        case .album(let album):
            Button { appState.openAlbum(album) } label: {
                Label("View Album", systemImage: "square.stack")
            }
            Button {
                appState.library.toggleSaveAlbum(album)
            } label: {
                let saved = appState.library.isAlbumSaved(album.browseId)
                Label(saved ? "Remove from Library" : "Add Album to Library", systemImage: saved ? "checkmark.circle.fill" : "plus")
            }
        case .artist(let artist):
            Button { appState.open(.artist(artist)) } label: {
                Label("View Artist", systemImage: "music.mic")
            }
            Button {
                appState.library.toggleSaveArtist(artist)
            } label: {
                let saved = appState.library.isArtistSaved(artist.browseId)
                Label(saved ? "Unfollow Artist" : "Favorite Artist", systemImage: saved ? "star.slash" : "star")
            }
        case .playlist(let playlist):
            Button { appState.openPlaylist(playlist) } label: {
                Label("View Playlist", systemImage: "music.note.list")
            }
        }
    }
}

// MARK: - Small UI Accents (Explicit Badge, Live Bars, Time Format)

public struct ExplicitBadge: View {
    public var body: some View {
        Text("E")
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 3.5)
            .padding(.vertical, 1)
            .background(Color.secondary.opacity(0.22), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
    }
}

public struct AnimatedNowPlayingBars: View {
    let color: Color
    @State private var animate = false

    public var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            Capsule().fill(color).frame(width: 2.5, height: animate ? 13 : 5)
                .animation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true), value: animate)
            Capsule().fill(color).frame(width: 2.5, height: animate ? 6 : 14)
                .animation(.easeInOut(duration: 0.38).repeatForever(autoreverses: true), value: animate)
            Capsule().fill(color).frame(width: 2.5, height: animate ? 11 : 4)
                .animation(.easeInOut(duration: 0.52).repeatForever(autoreverses: true), value: animate)
        }
        .frame(height: 14)
        .onAppear { animate = true }
    }
}

public func formatPlaybackTime(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    let hrs = total / 3600
    let mins = (total % 3600) / 60
    let secs = total % 60
    if hrs > 0 {
        return String(format: "%d:%02d:%02d", hrs, mins, secs)
    }
    return String(format: "%d:%02d", mins, secs)
}

// MARK: - Interactive Waveform Seek Bar (Convx 1.4 Signature Feature) & Apple Scrubber

public struct WaveformSeekBarView: View {
    let bars: [CGFloat]
    let progress: Double
    let accentColor: Color
    let trackColor: Color
    let onSeekFraction: (Double) -> Void

    @State private var dragFraction: Double?

    public var body: some View {
        GeometryReader { geo in
            let activeFrac = dragFraction ?? progress
            HStack(alignment: .center, spacing: 2) {
                ForEach(Array(bars.enumerated()), id: \.offset) { idx, amp in
                    let barFrac = Double(idx) / Double(max(bars.count - 1, 1))
                    Capsule()
                        .fill(barFrac <= activeFrac ? accentColor : trackColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, geo.size.height * amp))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = max(0, min(1, value.location.x / max(geo.size.width, 1)))
                        dragFraction = frac
                    }
                    .onEnded { value in
                        let frac = max(0, min(1, value.location.x / max(geo.size.width, 1)))
                        dragFraction = nil
                        onSeekFraction(frac)
                    }
            )
        }
    }
}

public struct AppleScrubberView: View {
    let progress: Double
    let buffered: Double
    let tint: Color
    let trackColor: Color
    let height: CGFloat
    let onSeekFraction: (Double) -> Void

    @State private var isHovered = false
    @State private var dragFraction: Double?

    public init(
        progress: Double,
        buffered: Double = 0,
        tint: Color,
        trackColor: Color = Color.primary.opacity(0.18),
        height: CGFloat = 4,
        onSeekFraction: @escaping (Double) -> Void
    ) {
        self.progress = progress
        self.buffered = buffered
        self.tint = tint
        self.trackColor = trackColor
        self.height = height
        self.onSeekFraction = onSeekFraction
    }

    public var body: some View {
        GeometryReader { geo in
            let activeFrac = max(0, min(1, dragFraction ?? progress))
            let barH = (isHovered || dragFraction != nil) ? height + 2.5 : height
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                    .frame(height: barH)
                if buffered > 0 {
                    Capsule()
                        .fill(trackColor.opacity(1.2))
                        .frame(width: geo.size.width * min(1, buffered), height: barH)
                }
                Capsule()
                    .fill(tint)
                    .frame(width: max(barH, geo.size.width * activeFrac), height: barH)
            }
            .frame(maxHeight: .infinity)
            .animation(.easeOut(duration: 0.14), value: isHovered)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragFraction = max(0, min(1, value.location.x / max(geo.size.width, 1)))
                    }
                    .onEnded { value in
                        let frac = max(0, min(1, value.location.x / max(geo.size.width, 1)))
                        dragFraction = nil
                        onSeekFraction(frac)
                    }
            )
        }
        .frame(height: 14)
    }
}
