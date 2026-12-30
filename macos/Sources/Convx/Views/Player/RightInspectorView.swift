import SwiftUI

// MARK: - macOS Music.app Right-Hand Slide-Out Inspector (Synced Lyrics & Playing Next)

public struct RightInspectorView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        VStack(spacing: 0) {
            // Segmented Switcher Header (Exact macOS Music.app Drawer Style)
            HStack(spacing: 8) {
                Picker("", selection: $appState.inspectorTab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        appState.showInspector = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider().opacity(0.4)

            switch appState.inspectorTab {
            case .lyrics:
                InspectorLyricsPane()
            case .queue:
                InspectorQueuePane()
            }
        }
        .frame(width: 332)
        .background(.ultraThinMaterial)
        .overlay(alignment: .leading) {
            Divider().opacity(0.5)
        }
    }
}

// MARK: - Inspector Synced Lyrics Pane

private struct InspectorLyricsPane: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var player = AudioPlayerManager.shared

    var body: some View {
        VStack(spacing: 0) {
            if let track = player.currentTrack {
                HStack(spacing: 10) {
                    CachedArtworkView(url: track.thumbnailSmallURL, cornerRadius: 6)
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(track.title)
                            .font(appState.appFont(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(track.artistDisplay)
                            .font(appState.appFont(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        appState.fullScreenShowsLyrics = true
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                            appState.showFullScreenPlayer = true
                        }
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("Expand Full-Screen Lyrics")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider().opacity(0.3)

                if appState.isLoadingLyrics {
                    VStack(spacing: 10) {
                        Spacer()
                        ProgressView()
                        Text("Fetching synced lyrics...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                } else if let lyrics = appState.currentLyrics, !lyrics.lines.isEmpty {
                    SyncedLyricsScrollView(
                        lyrics: lyrics,
                        fontSize: 19,
                        isFullScreen: false,
                        accentColor: appState.effectiveAccentColor,
                        blurInactive: appState.library.preferences.blurInactiveLyrics,
                        wordLevelHighlight: appState.library.preferences.wordLevelLyricsHighlight
                    ) { targetTime in
                        player.seek(to: targetTime)
                    }

                    HStack {
                        Label(lyrics.providerName, systemImage: lyrics.isWordSynced ? "sparkles" : "text.quote")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            appState.refreshCurrentLyrics()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Refetch Lyrics")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.thinMaterial)
                } else {
                    ContentUnavailableView(
                        "No Lyrics Available",
                        systemImage: "quote.bubble",
                        description: Text("No synchronized or plain lyrics were found for this track.")
                    )
                }
            } else {
                ContentUnavailableView(
                    "Lyrics",
                    systemImage: "quote.bubble",
                    description: Text("Play a song to view real-time synced Apple Music & Convx lyrics.")
                )
            }
        }
    }
}

// MARK: - Inspector Playing Next Queue Pane

private struct InspectorQueuePane: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var player = AudioPlayerManager.shared

    var body: some View {
        VStack(spacing: 0) {
            // Queue Controls Row (Autoplay Infinity + Clear)
            HStack {
                Text("Playing Next")
                    .font(appState.appFont(size: 13.5, weight: .bold))
                Spacer()
                Button {
                    appState.library.preferences.autoplayRadio.toggle()
                    appState.showToast(appState.library.preferences.autoplayRadio ? "Autoplay Radio On" : "Autoplay Radio Off")
                } label: {
                    Image(systemName: "infinity")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(appState.library.preferences.autoplayRadio ? .white : .secondary)
                        .frame(width: 28, height: 24)
                        .background(
                            appState.library.preferences.autoplayRadio ? appState.effectiveAccentColor : Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Infinite Autoplay Radio")

                if player.queue.count > player.currentIndex + 1 {
                    Button("Clear") {
                        player.clearUpNext()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(appState.effectiveAccentColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.3)

            if player.queue.isEmpty {
                ContentUnavailableView(
                    "Queue is Empty",
                    systemImage: "list.bullet",
                    description: Text("Choose a song, album, or radio station to start listening.")
                )
            } else {
                List {
                    if let current = player.currentTrack {
                        Section("Now Playing") {
                            QueueRowItem(track: current, isCurrent: true, onTap: { player.togglePlayPause() }, onDelete: nil)
                        }
                    }

                    let upNextStart = max(0, player.currentIndex + 1)
                    if upNextStart < player.queue.count {
                        Section("Up Next (\(player.queue.count - upNextStart))") {
                            ForEach(upNextStart..<player.queue.count, id: \.self) { idx in
                                let track = player.queue[idx]
                                QueueRowItem(
                                    track: track,
                                    isCurrent: false,
                                    onTap: { player.jumpToQueueIndex(idx) },
                                    onDelete: { player.removeFromQueue(at: idx) }
                                )
                            }
                            .onMove { offsets, dest in
                                let shiftedSource = IndexSet(offsets.map { $0 + upNextStart })
                                player.moveQueueItem(from: shiftedSource, to: dest + upNextStart)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .padding(.bottom, 86)
            }
        }
    }
}

private struct QueueRowItem: View {
    @EnvironmentObject private var appState: AppState
    let track: Track
    let isCurrent: Bool
    let onTap: () -> Void
    let onDelete: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            CachedArtworkView(url: track.thumbnailSmallURL, cornerRadius: 5)
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(appState.appFont(size: 13, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(isCurrent ? appState.effectiveAccentColor : .primary)
                    .lineLimit(1)
                Text(track.artistDisplay)
                    .font(appState.appFont(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if isHovered, let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                Text(track.durationFormatted)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onTap)
    }
}

// MARK: - Reusable Apple Music / Convx Word-Level Synced Lyrics Scroll View

public struct SyncedLyricsScrollView: View {
    @ObservedObject private var clock = PlaybackClock.shared
    let lyrics: LoadedLyrics
    let fontSize: CGFloat
    let isFullScreen: Bool
    let accentColor: Color
    let blurInactive: Bool
    let wordLevelHighlight: Bool
    let onSeek: (Double) -> Void

    private var currentTime: Double { clock.currentTime }

    private var activeIndex: Int? {
        guard lyrics.isSynced else { return nil }
        var found: Int?
        for (i, line) in lyrics.lines.enumerated() {
            if currentTime >= line.startTime - 0.12 {
                found = i
            } else {
                break
            }
        }
        return found
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: isFullScreen ? 24 : 16) {
                    Spacer().frame(height: isFullScreen ? 80 : 24)
                    ForEach(Array(lyrics.lines.enumerated()), id: \.element.id) { idx, line in
                        let isActive = (activeIndex == idx)
                        let distance = activeIndex.map { abs($0 - idx) } ?? 0
                        let isPast = activeIndex.map { idx < $0 } ?? false

                        LyricLineRow(
                            line: line,
                            currentTime: currentTime,
                            isActive: isActive,
                            isPast: isPast,
                            distance: distance,
                            fontSize: fontSize,
                            isFullScreen: isFullScreen,
                            isSynced: lyrics.isSynced,
                            blurInactive: blurInactive,
                            wordLevelHighlight: wordLevelHighlight
                        )
                        .id(line.id)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if lyrics.isSynced {
                                onSeek(line.startTime)
                            }
                        }
                    }
                    Spacer().frame(height: isFullScreen ? 260 : 120)
                }
                .padding(.horizontal, isFullScreen ? 32 : 16)
            }
            .onChange(of: activeIndex) { _, newIdx in
                guard let idx = newIdx, idx < lyrics.lines.count else { return }
                withAnimation(.spring(response: 0.55, dampingFraction: 0.85)) {
                    proxy.scrollTo(lyrics.lines[idx].id, anchor: isFullScreen ? UnitPoint(x: 0.5, y: 0.36) : .center)
                }
            }
        }
    }
}

private struct LyricLineRow: View {
    let line: LyricLine
    let currentTime: Double
    let isActive: Bool
    let isPast: Bool
    let distance: Int
    let fontSize: CGFloat
    let isFullScreen: Bool
    let isSynced: Bool
    let blurInactive: Bool
    let wordLevelHighlight: Bool

    @State private var isHovered = false

    private var foregroundBase: Color {
        isFullScreen ? .white : .primary
    }

    private var lineOpacity: Double {
        if !isSynced { return 0.92 }
        if isActive { return 1.0 }
        if isHovered { return 0.78 }
        return isPast ? 0.30 : 0.40
    }

    private var lineBlur: CGFloat {
        guard isSynced && blurInactive && !isActive && !isHovered else { return 0 }
        return min(CGFloat(distance) * 0.95, isFullScreen ? 3.2 : 1.6)
    }

    var body: some View {
        VStack(alignment: line.voiceSide == .trailing ? .trailing : .leading, spacing: 5) {
            if line.isInstrumental {
                InstrumentalDotsView(isActive: isActive, color: foregroundBase)
            } else if isActive && wordLevelHighlight && line.isWordSynced {
                WordSyncedAttributedText(
                    words: line.words,
                    currentTime: currentTime,
                    fontSize: fontSize,
                    baseColor: foregroundBase
                )
            } else {
                Text(line.text)
                    .font(.system(size: fontSize, weight: .bold, design: .rounded))
                    .foregroundStyle(foregroundBase.opacity(lineOpacity))
                    .multilineTextAlignment(line.voiceSide == .trailing ? .trailing : .leading)
            }

            if let bg = line.backgroundText, !bg.isEmpty {
                Text(bg)
                    .font(.system(size: max(13, fontSize * 0.58), weight: .semibold, design: .rounded))
                    .italic()
                    .foregroundStyle(foregroundBase.opacity(isActive ? 0.72 : 0.28))
                    .multilineTextAlignment(line.voiceSide == .trailing ? .trailing : .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: line.voiceSide == .trailing ? .trailing : .leading)
        .scaleEffect(isActive ? 1.03 : 0.98, anchor: line.voiceSide == .trailing ? .trailing : .leading)
        .blur(radius: lineBlur)
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: isActive)
        .onHover { isHovered = $0 }
    }
}

private struct WordSyncedAttributedText: View {
    let words: [LyricWord]
    let currentTime: Double
    let fontSize: CGFloat
    let baseColor: Color

    var body: some View {
        let attributed: AttributedString = {
            var full = AttributedString()
            for (idx, word) in words.enumerated() {
                var part = AttributedString(idx == 0 ? word.text : " " + word.text)
                let progress: Double
                if currentTime >= word.endTime {
                    progress = 1.0
                } else if currentTime <= word.startTime {
                    progress = 0.0
                } else {
                    progress = (currentTime - word.startTime) / max(0.05, word.endTime - word.startTime)
                }
                let alpha = 0.36 + 0.64 * progress
                part.foregroundColor = baseColor.opacity(alpha)
                full.append(part)
            }
            return full
        }()

        Text(attributed)
            .font(.system(size: fontSize, weight: .bold, design: .rounded))
            .shadow(color: baseColor.opacity(0.24), radius: 10)
    }
}

private struct InstrumentalDotsView: View {
    let isActive: Bool
    let color: Color
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(color.opacity(isActive ? (pulse ? 0.95 : 0.45) : 0.22))
                    .frame(width: 9, height: 9)
                    .scaleEffect(isActive && pulse ? 1.2 : 0.88)
                    .animation(
                        .easeInOut(duration: 0.75).repeatForever(autoreverses: true).delay(Double(i) * 0.2),
                        value: pulse
                    )
            }
        }
        .padding(.vertical, 6)
        .onAppear { pulse = true }
    }
}
