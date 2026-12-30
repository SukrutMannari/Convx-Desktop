import SwiftUI
import AppKit

// MARK: - Audio Tools Popover (Real-Time 10-Band EQ, Playback Speed, Crossfade & Sleep Timer)

public struct AudioToolsPopoverView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var selectedTab = 0

    public var body: some View {
        VStack(spacing: 14) {
            Picker("", selection: $selectedTab) {
                Text("Equalizer").tag(0)
                Text("Speed & Mix").tag(1)
                Text("Sleep Timer").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if selectedTab == 0 {
                EqualizerPanelView()
            } else if selectedTab == 1 {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Playback Speed")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(String(format: "%.2f×", appState.library.preferences.playbackSpeed))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(appState.effectiveAccentColor)
                        }
                        Slider(value: Binding(
                            get: { appState.library.preferences.playbackSpeed },
                            set: {
                                appState.library.preferences.playbackSpeed = $0
                                player.playbackRate = Float($0)
                            }
                        ), in: 0.5...2.0, step: 0.05)
                        .tint(appState.effectiveAccentColor)

                        HStack(spacing: 6) {
                            ForEach([0.75, 1.0, 1.25, 1.5], id: \.self) { speed in
                                Button(String(format: "%.2g×", speed)) {
                                    appState.library.preferences.playbackSpeed = speed
                                    player.playbackRate = Float(speed)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Crossfade")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            let cf = appState.library.preferences.crossfadeSeconds
                            Text(cf < 0.5 ? "Off" : "\(Int(cf))s")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(appState.effectiveAccentColor)
                        }
                        Slider(value: $appState.library.preferences.crossfadeSeconds, in: 0...12, step: 1)
                            .tint(appState.effectiveAccentColor)
                        Text("Smoothly blends outgoing and incoming tracks with equal-power fade.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Sleep Timer")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if let rem = player.sleepTimerRemaining {
                            Text(formatPlaybackTime(rem))
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(appState.effectiveAccentColor)
                        } else if player.sleepTimerOption == .endOfTrack {
                            Text("End of Track")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(appState.effectiveAccentColor)
                        }
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach([5, 15, 30, 45, 60], id: \.self) { mins in
                            Button("\(mins) min") {
                                player.setSleepTimer(.minutes(mins))
                                appState.showToast("Sleep timer set for \(mins) min")
                            }
                            .buttonStyle(.bordered)
                            .tint(player.sleepTimerOption == .minutes(mins) ? appState.effectiveAccentColor : nil)
                        }
                        Button("End Track") {
                            player.setSleepTimer(.endOfTrack)
                            appState.showToast("Will pause after current track")
                        }
                        .buttonStyle(.bordered)
                        .tint(player.sleepTimerOption == .endOfTrack ? appState.effectiveAccentColor : nil)
                    }

                    if player.sleepTimerOption != .off {
                        Button("Turn Off Sleep Timer", role: .destructive) {
                            player.cancelSleepTimer()
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.red)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 410)
    }
}

// MARK: - 10-Band Real-Time Parametric Equalizer UI

public struct EqualizerPanelView: View {
    @EnvironmentObject private var appState: AppState

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("10-Band Equalizer", isOn: $appState.library.preferences.eqEnabled)
                    .toggleStyle(.switch)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Picker("Preset", selection: Binding(
                    get: { appState.library.preferences.eqPresetId },
                    set: { newId in
                        appState.library.preferences.eqPresetId = newId
                        if let preset = EQPreset.builtIn.first(where: { $0.id == newId }) {
                            appState.library.preferences.eqBands = preset.bands
                        }
                    }
                )) {
                    ForEach(EQPreset.builtIn) { preset in
                        Text(preset.name).tag(preset.id)
                    }
                    Text("Custom").tag("custom")
                }
                .labelsHidden()
                .frame(width: 138)
            }

            HStack {
                Text("Preamp")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: Binding(
                    get: { Double(appState.library.preferences.eqPreamp) },
                    set: { appState.library.preferences.eqPreamp = Float($0) }
                ), in: -12...12, step: 0.5)
                .tint(appState.effectiveAccentColor)
                Text(String(format: "%+.1f dB", appState.library.preferences.eqPreamp))
                    .font(.caption.monospacedDigit())
                    .frame(width: 54, alignment: .trailing)
            }

            // 10 Interactive Band Sliders
            HStack(spacing: 6) {
                ForEach(0..<10, id: \.self) { idx in
                    VStack(spacing: 4) {
                        Text(String(format: "%+.0f", appState.library.preferences.eqBands[idx]))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.secondary)

                        VerticalEQSlider(
                            value: Binding(
                                get: { Double(appState.library.preferences.eqBands[idx]) },
                                set: { val in
                                    appState.library.preferences.eqBands[idx] = Float(val)
                                    appState.library.preferences.eqPresetId = "custom"
                                }
                            ),
                            range: -12...12,
                            tint: appState.effectiveAccentColor,
                            enabled: appState.library.preferences.eqEnabled
                        )
                        .frame(width: 28, height: 118)

                        Text(EQPreset.frequencyLabels[idx])
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .opacity(appState.library.preferences.eqEnabled ? 1.0 : 0.48)
        }
    }
}

private struct VerticalEQSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let tint: Color
    let enabled: Bool

    var body: some View {
        GeometryReader { geo in
            let norm = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let yPos = geo.size.height * (1.0 - norm)
            let midY = geo.size.height * 0.5

            ZStack {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 4)

                // Zero dB tick
                Rectangle()
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 10, height: 1)
                    .position(x: geo.size.width / 2, y: midY)

                // Active gain fill from center
                let barTop = min(midY, yPos)
                let barHeight = max(2, abs(yPos - midY))
                Capsule()
                    .fill(enabled ? tint : .secondary)
                    .frame(width: 4, height: barHeight)
                    .position(x: geo.size.width / 2, y: barTop + barHeight / 2)

                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .frame(width: 12, height: 12)
                    .position(x: geo.size.width / 2, y: yPos)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let frac = 1.0 - max(0, min(1, drag.location.y / max(geo.size.height, 1)))
                        let raw = range.lowerBound + frac * (range.upperBound - range.lowerBound)
                        value = (raw * 2).rounded() / 2 // 0.5 dB steps
                    }
            )
        }
    }
}

// MARK: - Convx macOS Preferences Window (⌘,)

public struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var downloads = DownloadManager.shared

    public var body: some View {
        TabView {
            AppearanceSettingsTab()
                .tabItem { Label("Appearance", systemImage: "paintbrush") }

            PlayerSettingsTab()
                .tabItem { Label("Playback", systemImage: "play.circle") }

            EqualizerSettingsTab()
                .tabItem { Label("Equalizer", systemImage: "slider.vertical.3") }

            AccountAndStorageSettingsTab()
                .tabItem { Label("Account & Storage", systemImage: "person.crop.circle") }
        }
        .frame(width: 580, height: 500)
    }
}

private struct AppearanceSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("Theme & Liquid Glass") {
                Picker("Appearance", selection: $appState.library.preferences.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                Picker("Accent Color", selection: $appState.library.preferences.accentTheme) {
                    ForEach(AccentTheme.allCases) { theme in
                        HStack {
                            Circle().fill(theme.baseColor).frame(width: 10, height: 10)
                            Text(theme.rawValue)
                        }
                        .tag(theme)
                    }
                }
                Picker("macOS 26 Glass Surface", selection: $appState.library.preferences.glassStyle) {
                    ForEach(LiquidGlassStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
            }

            Section("Convx Typography (Bundled Fonts)") {
                Picker("App Font", selection: $appState.library.preferences.fontChoice) {
                    ForEach(ConvxFontChoice.allCases) { choice in
                        Text(choice.rawValue).tag(choice)
                    }
                }
                Toggle("Use Chillax Display Wordmark", isOn: $appState.library.preferences.useChillaxWordmark)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Live Typography Preview")
                        .font(appState.appFont(size: 18, weight: .bold))
                    Text("Just Listen — Ad-Free YouTube Music with Apple Music Liquid Glass.")
                        .font(appState.appFont(size: 13))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
    }
}

private struct PlayerSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Form {
            Section("Audio & Streaming (Zero Ads)") {
                Picker("Streaming Quality", selection: $appState.library.preferences.audioQuality) {
                    ForEach(AudioQualityPreference.allCases) { q in
                        Text(q.rawValue).tag(q)
                    }
                }
                HStack {
                    Text("Crossfade Duration")
                    Spacer()
                    Slider(value: $appState.library.preferences.crossfadeSeconds, in: 0...12, step: 1)
                        .frame(width: 180)
                    Text(appState.library.preferences.crossfadeSeconds < 0.5 ? "Off" : "\(Int(appState.library.preferences.crossfadeSeconds))s")
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                }
                Toggle("Infinite Autoplay Radio", isOn: $appState.library.preferences.autoplayRadio)
                Toggle("Apple Music Animated Motion Artwork", isOn: $appState.library.preferences.animatedArtworkEnabled)
            }

            Section("Mini Player & Full-Screen Lyrics") {
                Picker("Floating Player Style", selection: $appState.library.preferences.miniPlayerStyle) {
                    ForEach(MiniPlayerBarStyle.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                Toggle("Convx Waveform Seek Bar in Player", isOn: $appState.library.preferences.waveformSeekBar)
                Toggle("One-Tap Full-Screen Lyrics Button", isOn: $appState.library.preferences.oneTapFullScreenLyrics)
                Toggle("Word-Level Karaoke Highlight (TTML)", isOn: $appState.library.preferences.wordLevelLyricsHighlight)
                Toggle("Blur Inactive Lyric Lines", isOn: $appState.library.preferences.blurInactiveLyrics)
                HStack {
                    Text("Full-Screen Lyrics Size")
                    Spacer()
                    Slider(value: $appState.library.preferences.lyricsFontSize, in: 20...42, step: 2)
                        .frame(width: 180)
                    Text("\(Int(appState.library.preferences.lyricsFontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct EqualizerSettingsTab: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            EqualizerPanelView()
                .padding(20)
            Spacer()
        }
    }
}

private struct AccountAndStorageSettingsTab: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var downloads = DownloadManager.shared
    @State private var showYTLogin = false
    @State private var showSpotifyLogin = false

    var body: some View {
        Form {
            Section("YouTube Music Account") {
                if let acct = appState.library.account {
                    HStack(spacing: 12) {
                        CachedArtworkView(url: acct.avatarURL.flatMap(URL.init), cornerRadius: 20, isCircular: true, placeholderSymbol: "person.fill")
                            .frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(acct.name).font(.headline)
                            if let handle = acct.handle {
                                Text(handle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Sync Now") {
                            Task {
                                await appState.library.syncYouTubeAccountData()
                                appState.showToast("Synced YouTube Music Library")
                            }
                        }
                        Button("Sign Out", role: .destructive) {
                            appState.library.signOutYouTubeAccount()
                        }
                    }
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Not Signed In")
                                .font(.headline)
                            Text("Sign in to sync your liked songs, playlists, and personalized Home feed. Ad-free playback works even signed out.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Sign In...") {
                            showYTLogin = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(appState.effectiveAccentColor)
                    }
                }
            }

            Section("Spotify Account (Free & Premium)") {
                if appState.isSpotifyConnected {
                    HStack(spacing: 12) {
                        CachedArtworkView(url: appState.library.spotifySession?.accountAvatarURL.flatMap(URL.init), cornerRadius: 20, isCircular: true, placeholderSymbol: "waveform.circle.fill")
                            .frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(appState.library.spotifySession?.accountName ?? "Spotify Account").font(.headline)
                            Text("\(appState.spotifyPlaylists.count) playlists • \(appState.spotifyLikedCount) liked songs")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Refresh") {
                            Task { await appState.refreshSpotifyLibrary(force: true) }
                        }
                        Button("Disconnect", role: .destructive) {
                            appState.disconnectSpotify()
                        }
                    }
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Not Connected")
                                .font(.headline)
                            Text("Connect any non-premium (Free) or Premium Spotify account to browse & import playlists and stream every track ad-free.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Connect Spotify...") {
                            showSpotifyLogin = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.114, green: 0.725, blue: 0.329))
                    }
                }
            }

            Section("Offline Downloads & Artwork Cache") {
                HStack {
                    Text("Offline Downloaded Songs")
                    Spacer()
                    let bytes = downloads.totalDownloadSizeBytes()
                    let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                    Text("\(downloads.downloadedTrackIds.count) tracks (\(formatted))")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Clear Artwork Cache") {
                        Task {
                            await ArtworkImageLoader.shared.clearDiskCache()
                            appState.showToast("Artwork Cache Cleared")
                        }
                    }
                    Spacer()
                    Button("Delete All Offline Downloads", role: .destructive) {
                        downloads.clearAllDownloads()
                        appState.showToast("Offline Downloads Cleared")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showYTLogin) {
            YouTubeLoginSheet { cookie, visitorData, dataSyncId in
                Task {
                    await appState.library.connectYouTubeAccount(cookie: cookie, visitorData: visitorData, dataSyncId: dataSyncId)
                    await appState.loadHome(force: true)
                    appState.showToast("Signed in to YouTube Music")
                }
            }
        }
        .sheet(isPresented: $showSpotifyLogin) {
            SpotifyLoginSheet { spDc, spKey, token in
                appState.connectSpotify(spDc: spDc, spKey: spKey, token: token)
                appState.showToast("Connected Spotify Account")
            }
        }
    }
}
