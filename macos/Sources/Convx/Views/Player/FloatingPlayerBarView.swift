import SwiftUI

// MARK: - macOS 26 Tahoe Apple Music Floating Liquid Glass Bottom Player Pill

public struct FloatingPlayerBarView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var showAudioTools = false
    @State private var isArtworkHovered = false

    public var body: some View {
        let glassStyle = appState.library.preferences.glassStyle
        let barStyle = appState.library.preferences.miniPlayerStyle

        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 14) {
                // Left Cluster: Playback Transport Controls (Apple Music macOS Style)
                HStack(spacing: 6) {
                    if barStyle != .compact {
                        Button { player.toggleShuffle() } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(player.isShuffled ? appState.effectiveAccentColor : .secondary)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .help("Shuffle")
                    }

                    Button { player.previousTrack() } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help("Previous Track (⌘←)")

                    Button { player.togglePlayPause() } label: {
                        ZStack {
                            if player.isLoading {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.primary)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                        }
                        .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .help("Play / Pause (Space)")

                    Button { player.nextTrack() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help("Next Track (⌘→)")

                    if barStyle != .compact {
                        Button { player.cycleRepeatMode() } label: {
                            Image(systemName: player.repeatMode.symbolName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(player.repeatMode == .off ? .secondary : appState.effectiveAccentColor)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .help("Repeat: \(player.repeatMode.rawValue.capitalized)")
                    }
                }

                Divider().frame(height: 30).opacity(0.35)

                // Center Cluster: Artwork + Track Info + Scrubber / Convx Waveform
                HStack(spacing: 12) {
                    // Clickable Artwork -> Full Screen Apple Music / Convx Mesh Player
                    ZStack {
                        if let img = player.artworkImage {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            CachedArtworkView(url: player.currentTrack?.thumbnailSmallURL, cornerRadius: 8)
                                .frame(width: 44, height: 44)
                        }
                        if isArtworkHovered && player.currentTrack != nil {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(.black.opacity(0.45))
                                .frame(width: 44, height: 44)
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                    .onHover { isArtworkHovered = $0 }
                    .onTapGesture {
                        guard player.currentTrack != nil else { return }
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                            appState.showFullScreenPlayer = true
                        }
                    }
                    .help("Open Full-Screen Player & Lyrics (⌘L)")

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if let track = player.currentTrack {
                                Text(track.title)
                                    .font(appState.appFont(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                Text("—")
                                    .foregroundStyle(.tertiary)
                                    .font(.caption)
                                Text(track.artistDisplay)
                                    .font(appState.appFont(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(player.audioQualityBadge)
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: Capsule())

                                let liked = appState.library.isLiked(track.id)
                                Button {
                                    appState.library.toggleLike(track)
                                } label: {
                                    Image(systemName: liked ? "heart.fill" : "heart")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(liked ? appState.effectiveAccentColor : .secondary)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Text("Not Playing")
                                    .font(appState.appFont(size: 13, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }

                        // Scrubber or Convx Waveform Seek Bar (isolated clock leaf — zero pill re-renders!)
                        FloatingPlayerScrubberView(
                            waveformEnabled: appState.library.preferences.waveformSeekBar,
                            waveformBars: player.waveformBars,
                            accentColor: appState.effectiveAccentColor
                        ) { targetSec in
                            player.seek(to: targetSec)
                        }
                    }
                    .frame(minWidth: 260, maxWidth: 460)
                }

                Divider().frame(height: 30).opacity(0.35)

                // Right Cluster: Volume + Lyrics + Up Next + EQ/Sleep Timer + Full Screen
                HStack(spacing: 8) {
                    if barStyle != .compact {
                        HStack(spacing: 6) {
                            Button { player.isMuted.toggle() } label: {
                                Image(systemName: volumeIcon)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)
                            }
                            .buttonStyle(.plain)

                            Slider(value: Binding(
                                get: { player.isMuted ? 0 : Double(player.volume) },
                                set: {
                                    player.isMuted = false
                                    player.volume = Float($0)
                                }
                            ), in: 0...1)
                            .controlSize(.mini)
                            .frame(width: 72)
                            .tint(appState.effectiveAccentColor)
                        }
                    }

                    Button { appState.toggleLyricsUI() } label: {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(appState.showInspector && appState.inspectorTab == .lyrics ? appState.effectiveAccentColor : .secondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help("Lyrics")

                    Button { appState.toggleQueueUI() } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(appState.showInspector && appState.inspectorTab == .queue ? appState.effectiveAccentColor : .secondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help("Playing Next Queue (⌘U)")

                    Button { showAudioTools.toggle() } label: {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(appState.library.preferences.eqEnabled || player.sleepTimerOption != .off ? appState.effectiveAccentColor : .secondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .help("Equalizer, Speed & Sleep Timer")
                    .popover(isPresented: $showAudioTools, arrowEdge: .top) {
                        AudioToolsPopoverView()
                            .environmentObject(appState)
                    }

                    if player.currentTrack != nil {
                        Button {
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                                appState.showFullScreenPlayer = true
                            }
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .help("Full-Screen Player (⌘L)")
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .convxGlass(in: Capsule(), style: glassStyle, interactive: false)
            .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    private var volumeIcon: String {
        if player.isMuted || player.volume <= 0.01 { return "speaker.slash.fill" }
        if player.volume < 0.35 { return "speaker.wave.1.fill" }
        if player.volume < 0.70 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }
}

private struct FloatingPlayerScrubberView: View {
    @ObservedObject private var clock = PlaybackClock.shared
    let waveformEnabled: Bool
    let waveformBars: [CGFloat]
    let accentColor: Color
    let onSeek: (Double) -> Void

    private var progress: Double {
        guard clock.duration > 0 else { return 0 }
        return min(1, max(0, clock.currentTime / clock.duration))
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(formatPlaybackTime(clock.currentTime))
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)

            if waveformEnabled && !waveformBars.isEmpty {
                WaveformSeekBarView(
                    bars: waveformBars,
                    progress: progress,
                    accentColor: accentColor,
                    trackColor: Color.primary.opacity(0.20)
                ) { frac in
                    onSeek(frac * clock.duration)
                }
                .frame(height: 16)
            } else {
                AppleScrubberView(
                    progress: progress,
                    buffered: clock.bufferedFraction,
                    tint: accentColor,
                    trackColor: Color.primary.opacity(0.16),
                    height: 4
                ) { frac in
                    onSeek(frac * clock.duration)
                }
            }

            Text("-\(formatPlaybackTime(max(0, clock.duration - clock.currentTime)))")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
        }
    }
}
