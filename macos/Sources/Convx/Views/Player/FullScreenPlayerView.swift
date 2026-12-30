import SwiftUI
import AVFoundation
import AppKit

// MARK: - Full-Screen Apple Music / Convx Mesh Gradient Player & Flow Lyrics

public struct FullScreenPlayerView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var rightPaneMode: FullScreenRightMode = .lyrics
    @State private var showAudioTools = false

    enum FullScreenRightMode: String, CaseIterable {
        case lyrics = "Lyrics"
        case queue = "Up Next"
        case ambient = "Ambient"
    }

    public var body: some View {
        ZStack {
            // Dynamic 4-Color Drifting Mesh Gradient (Ported directly from Convx MeshGradientBackground.kt)
            ConvxMeshGradientBackdrop(palette: player.artworkPalette)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                // Top Bar (Close Pill + Mode Switcher + Quality Badge)
                HStack(spacing: 12) {
                    Button {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) {
                            appState.showFullScreenPlayer = false
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 13, weight: .bold))
                            Text("Close")
                                .font(appState.appFont(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.escape, modifiers: [])

                    Spacer()

                    // Right-Pane Presentation Mode Switcher
                    HStack(spacing: 4) {
                        ForEach(FullScreenRightMode.allCases, id: \.self) { mode in
                            Button {
                                withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                                    rightPaneMode = mode
                                }
                            } label: {
                                Text(mode.rawValue)
                                    .font(appState.appFont(size: 12.5, weight: .semibold))
                                    .foregroundStyle(rightPaneMode == mode ? .black : .white.opacity(0.84))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(rightPaneMode == mode ? Color.white : Color.clear, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(.white.opacity(0.13), in: Capsule())

                    Spacer()

                    Text(player.audioQualityBadge)
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.white.opacity(0.14), in: Capsule())
                }
                .padding(.horizontal, 28)
                .padding(.top, 20)

                // Main Split Body: Left Artwork + Controls | Right Synced Flow Lyrics / Queue
                HStack(spacing: 40) {
                    // Left Column (Centered if Ambient mode)
                    VStack(spacing: 22) {
                        Spacer(minLength: 10)

                        // Floating Artwork / Apple Motion Canvas Card
                        ZStack {
                            if let img = player.artworkImage {
                                Image(nsImage: img)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                CachedArtworkView(url: player.currentTrack?.highResArtworkURL, cornerRadius: 18)
                            }

                            if appState.library.preferences.animatedArtworkEnabled,
                               let motionURL = appState.currentMotionArtworkURL {
                                LoopingMotionArtworkView(url: motionURL)
                                    .transition(.opacity.animation(.easeInOut(duration: 0.6)))
                            }
                        }
                        .frame(
                            width: rightPaneMode == .ambient ? 410 : 344,
                            height: rightPaneMode == .ambient ? 410 : 344
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.42), radius: 34, y: 18)
                        .scaleEffect(player.isPlaying ? 1.0 : 0.93)
                        .animation(.spring(response: 0.5, dampingFraction: 0.78), value: player.isPlaying)

                        // Track Title, Artist & Favorite Row
                        if let track = player.currentTrack {
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(track.title)
                                            .font(appState.appFont(size: 22, weight: .bold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        if track.isExplicit {
                                            Text("E")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(.white.opacity(0.85))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 3))
                                        }
                                    }
                                    Button {
                                        if let first = track.artists.first, let bid = first.browseId {
                                            appState.showFullScreenPlayer = false
                                            appState.openArtist(browseId: bid, name: first.name)
                                        }
                                    } label: {
                                        Text(track.artistDisplay)
                                            .font(appState.appFont(size: 16, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.76))
                                            .lineLimit(1)
                                    }
                                    .buttonStyle(.plain)
                                }
                                Spacer()

                                let liked = appState.library.isLiked(track.id)
                                Button { appState.library.toggleLike(track) } label: {
                                    Image(systemName: liked ? "heart.fill" : "heart")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(liked ? ConvxColors.appleMusicRed : .white.opacity(0.85))
                                        .frame(width: 36, height: 36)
                                        .background(.white.opacity(0.14), in: Circle())
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    TrackContextMenu(track: track)
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.88))
                                        .frame(width: 36, height: 36)
                                        .background(.white.opacity(0.14), in: Circle())
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .frame(width: 36)
                            }
                            .frame(width: rightPaneMode == .ambient ? 410 : 344)
                        }

                        // Scrubber or Waveform + Timestamps (isolated clock leaf!)
                        FullScreenScrubberView(
                            waveformEnabled: appState.library.preferences.waveformSeekBar,
                            waveformBars: player.waveformBars
                        ) { sec in
                            player.seek(to: sec)
                        }
                        .frame(width: rightPaneMode == .ambient ? 410 : 344)

                        // Large Apple Music Transport Row
                        HStack(spacing: 28) {
                            Button { player.toggleShuffle() } label: {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(player.isShuffled ? .white : .white.opacity(0.55))
                            }
                            .buttonStyle(.plain)

                            Button { player.previousTrack() } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 26, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)

                            Button { player.togglePlayPause() } label: {
                                ZStack {
                                    if player.isLoading {
                                        ProgressView().tint(.white)
                                    } else {
                                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: 36, weight: .bold))
                                            .foregroundStyle(.white)
                                            .contentTransition(.symbolEffect(.replace))
                                    }
                                }
                                .frame(width: 56, height: 56)
                            }
                            .buttonStyle(.plain)

                            Button { player.nextTrack() } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 26, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)

                            Button { player.cycleRepeatMode() } label: {
                                Image(systemName: player.repeatMode.symbolName)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(player.repeatMode == .off ? .white.opacity(0.55) : .white)
                            }
                            .buttonStyle(.plain)
                        }

                        // Volume & Audio Tools Row
                        HStack(spacing: 12) {
                            Image(systemName: "speaker.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.65))
                            Slider(value: Binding(
                                get: { player.isMuted ? 0 : Double(player.volume) },
                                set: {
                                    player.isMuted = false
                                    player.volume = Float($0)
                                }
                            ), in: 0...1)
                            .tint(.white)
                            Image(systemName: "speaker.wave.3.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.65))

                            Button { showAudioTools.toggle() } label: {
                                Image(systemName: "slider.vertical.3")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(width: 30, height: 30)
                                    .background(.white.opacity(0.14), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .popover(isPresented: $showAudioTools, arrowEdge: .top) {
                                AudioToolsPopoverView()
                                    .environmentObject(appState)
                            }
                        }
                        .frame(width: rightPaneMode == .ambient ? 410 : 344)

                        Spacer(minLength: 10)
                    }
                    .frame(maxWidth: rightPaneMode == .ambient ? .infinity : 430)

                    // Right Column: Immersive Synced Lyrics or Up Next Queue
                    if rightPaneMode != .ambient {
                        Group {
                            if rightPaneMode == .lyrics {
                                if appState.isLoadingLyrics {
                                    VStack(spacing: 12) {
                                        ProgressView().tint(.white)
                                        Text("Fetching word-synced lyrics...")
                                            .foregroundStyle(.white.opacity(0.75))
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                } else if let lyrics = appState.currentLyrics, !lyrics.lines.isEmpty {
                                    VStack(spacing: 0) {
                                        SyncedLyricsScrollView(
                                            lyrics: lyrics,
                                            fontSize: CGFloat(appState.library.preferences.lyricsFontSize),
                                            isFullScreen: true,
                                            accentColor: .white,
                                            blurInactive: appState.library.preferences.blurInactiveLyrics,
                                            wordLevelHighlight: appState.library.preferences.wordLevelLyricsHighlight
                                        ) { sec in
                                            player.seek(to: sec)
                                        }
                                        HStack {
                                            Label(lyrics.providerName, systemImage: lyrics.isWordSynced ? "sparkles" : "text.quote")
                                                .font(.caption)
                                                .foregroundStyle(.white.opacity(0.6))
                                            Spacer()
                                        }
                                        .padding(.horizontal, 32)
                                        .padding(.bottom, 12)
                                    }
                                } else {
                                    VStack(spacing: 10) {
                                        Image(systemName: "quote.bubble")
                                            .font(.system(size: 40))
                                            .foregroundStyle(.white.opacity(0.45))
                                        Text("Lyrics Not Available")
                                            .font(appState.appFont(size: 20, weight: .bold))
                                            .foregroundStyle(.white.opacity(0.85))
                                        Text("Enjoy the ambient motion visuals and mesh gradient.")
                                            .font(.subheadline)
                                            .foregroundStyle(.white.opacity(0.6))
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            } else {
                                // Queue in Full Screen
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 8) {
                                        Text("Playing Next")
                                            .font(appState.appFont(size: 22, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.bottom, 6)
                                        ForEach(Array(player.queue.enumerated()), id: \.offset) { idx, t in
                                            let isCur = idx == player.currentIndex
                                            HStack(spacing: 12) {
                                                CachedArtworkView(url: t.thumbnailSmallURL, cornerRadius: 6)
                                                    .frame(width: 42, height: 42)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(t.title)
                                                        .font(appState.appFont(size: 14, weight: isCur ? .bold : .medium))
                                                        .foregroundStyle(.white)
                                                        .lineLimit(1)
                                                    Text(t.artistDisplay)
                                                        .font(appState.appFont(size: 12.5))
                                                        .foregroundStyle(.white.opacity(0.7))
                                                        .lineLimit(1)
                                                }
                                                Spacer()
                                                if isCur {
                                                    AnimatedNowPlayingBars(color: .white)
                                                } else {
                                                    Text(t.durationFormatted)
                                                        .font(.caption.monospacedDigit())
                                                        .foregroundStyle(.white.opacity(0.55))
                                                }
                                            }
                                            .padding(8)
                                            .background(isCur ? .white.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 10))
                                            .contentShape(Rectangle())
                                            .onTapGesture { player.jumpToQueueIndex(idx) }
                                        }
                                    }
                                    .padding(24)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(.horizontal, 36)
                .padding(.bottom, 24)
            }
        }
    }
}

// MARK: - Isolated Full-Screen Scrubber Leaf View

private struct FullScreenScrubberView: View {
    @ObservedObject private var clock = PlaybackClock.shared
    let waveformEnabled: Bool
    let waveformBars: [CGFloat]
    let onSeek: (Double) -> Void

    private var progress: Double {
        guard clock.duration > 0 else { return 0 }
        return min(1, max(0, clock.currentTime / clock.duration))
    }

    var body: some View {
        VStack(spacing: 6) {
            if waveformEnabled && !waveformBars.isEmpty {
                WaveformSeekBarView(
                    bars: waveformBars,
                    progress: progress,
                    accentColor: .white,
                    trackColor: .white.opacity(0.28)
                ) { frac in
                    onSeek(frac * clock.duration)
                }
                .frame(height: 22)
            } else {
                AppleScrubberView(
                    progress: progress,
                    buffered: clock.bufferedFraction,
                    tint: .white,
                    trackColor: .white.opacity(0.25),
                    height: 6
                ) { frac in
                    onSeek(frac * clock.duration)
                }
            }

            HStack {
                Text(formatPlaybackTime(clock.currentTime))
                Spacer()
                Text("-\(formatPlaybackTime(max(0, clock.duration - clock.currentTime)))")
            }
            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.68))
        }
    }
}

// MARK: - Convx 4-Color Drifting Mesh Gradient Backdrop (Metal-Accelerated, Zero Full-Screen Blur Cost!)

public struct ConvxMeshGradientBackdrop: View {
    let palette: ArtworkPalette

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate * 0.22
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.06, green: 0.06, blue: 0.09)))

                let anchors: [(CGFloat, CGFloat, Double)] = [
                    (0.22, 0.24, 1.0),
                    (0.78, 0.22, 0.85),
                    (0.74, 0.78, 1.15),
                    (0.24, 0.76, 0.92)
                ]
                let colors = palette.meshColors
                let radius = max(size.width, size.height) * 0.78

                for i in 0..<min(4, colors.count) {
                    let (ax, ay, spd) = anchors[i]
                    let cx = (ax + 0.14 * CGFloat(cos(t * spd + Double(i) * 1.7))) * size.width
                    let cy = (ay + 0.14 * CGFloat(sin(t * spd * 0.9 + Double(i) * 2.3))) * size.height
                    let center = CGPoint(x: cx, y: cy)
                    // Smooth Gaussian-like radial falloff eliminates need for expensive full-screen .blur(radius: 56)!
                    let grad = Gradient(stops: [
                        .init(color: colors[i].opacity(0.84), location: 0.0),
                        .init(color: colors[i].opacity(0.54), location: 0.32),
                        .init(color: colors[i].opacity(0.22), location: 0.62),
                        .init(color: colors[i].opacity(0.05), location: 0.84),
                        .init(color: colors[i].opacity(0.0), location: 1.0)
                    ])
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)),
                        with: .radialGradient(grad, center: center, startRadius: 0, endRadius: radius)
                    )
                }

                // Readability scrim matching Convx MeshGradientBackground.kt
                let scrim = Gradient(colors: [.black.opacity(0.14), .black.opacity(0.42)])
                ctx.fill(
                    Path(CGRect(origin: .zero, size: size)),
                    with: .linearGradient(scrim, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height))
                )
            }
            .drawingGroup()
        }
        .animation(.easeInOut(duration: 1.4), value: palette)
    }
}

// MARK: - Apple Music Motion Artwork Silent Looping Player

private struct LoopingMotionArtworkView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> MotionPlayerNSView {
        let view = MotionPlayerNSView()
        view.play(url: url)
        return view
    }

    func updateNSView(_ nsView: MotionPlayerNSView, context: Context) {
        nsView.play(url: url)
    }

    final class MotionPlayerNSView: NSView {
        private var queuePlayer: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var playerLayer: AVPlayerLayer?
        private var currentURL: URL?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            let pLayer = AVPlayerLayer()
            pLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(pLayer)
            self.playerLayer = pLayer
        }

        required init?(coder: NSCoder) { fatalError() }

        override func layout() {
            super.layout()
            playerLayer?.frame = bounds
        }

        func play(url: URL) {
            guard currentURL != url else { return }
            currentURL = url
            looper?.disableLooping()
            queuePlayer?.pause()

            let item = AVPlayerItem(url: url)
            let player = AVQueuePlayer(playerItem: item)
            player.isMuted = true
            player.actionAtItemEnd = .none
            let looper = AVPlayerLooper(player: player, templateItem: item)

            self.queuePlayer = player
            self.looper = looper
            self.playerLayer?.player = player
            player.play()
        }
    }
}
