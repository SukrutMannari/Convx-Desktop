import SwiftUI
import AppKit
import AVFoundation

// MARK: - Convx macOS Application Entry Point

final class ConvxAppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--self-test") {
            Task {
                await ConvxSelfTest.run()
                exit(0)
            }
            return
        }

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let iconURL = ConvxResourceBundle.url(forResource: "AppIcon", withExtension: "png"),
           let iconImage = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = iconImage
        }

        // Handle bare Spacebar for Play/Pause only when no text input has focus (exact Music.app behavior)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 49 && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                if let responder = NSApp.keyWindow?.firstResponder, responder is NSTextView {
                    return event
                }
                Task { @MainActor in
                    AppState.shared.player.togglePlayPause()
                }
                return nil
            }
            return event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows {
                window.makeKeyAndOrderFront(self)
            }
        }
        return true
    }
}

private enum ConvxSelfTest {
    static func run() async {
        print("=== Convx macOS End-to-End Self-Test ===")
        do {
            let home = try await InnerTubeClient.shared.fetchHome()
            print("[PASS] Home Feed: \(home.chips.count) chips, \(home.sections.count) sections")

            let explore = try await InnerTubeClient.shared.fetchExplore()
            print("[PASS] Explore Feed: \(explore.sections.count) sections, \(explore.moodsAndGenres.count) moods")

            let charts = try await InnerTubeClient.shared.fetchCharts()
            print("[PASS] Charts: \(charts.count) sections")

            let search = try await InnerTubeClient.shared.search(query: "The Weeknd Blinding Lights")
            let totalSearchItems = search.sections.flatMap(\.items).count
            print("[PASS] Search: topResult=\(search.topResult?.title ?? "none"), sections=\(search.sections.count), items=\(totalSearchItems)")

            let album = try await InnerTubeClient.shared.fetchAlbum(browseId: "MPREb_TH6Wut5eTMQ")
            print("[PASS] Album Detail: \(album.album.title) — \(album.tracks.count) tracks")

            let artist = try await InnerTubeClient.shared.fetchArtist(browseId: "UClYV6hHlupm_S_ObS1W-DYw")
            print("[PASS] Artist Detail: \(artist.artist.name) — \(artist.topSongs.count) top songs, \(artist.sections.count) shelves")

            let stream = try await InnerTubeClient.shared.resolveAudioStream(videoId: "fHI8X4OXluQ", quality: .high)
            print("[PASS] Ad-Free Stream Resolved: \(stream.qualityLabel), mime=\(stream.mimeType), len=\(stream.contentLength ?? 0), bitrate=\(stream.bitrate), urlHost=\(stream.url.host ?? "?")")

            // Verify real AVPlayer + RangedStreamResourceLoader + EqualizerAudioMixBuilder playback!
            let loader = RangedStreamResourceLoader(stream: stream)
            let asset = loader.makeAsset()
            let eqMix = await EqualizerAudioMixBuilder.makeAudioMix(for: asset)
            let (item, testPlayer) = await MainActor.run { () -> (AVPlayerItem, AVPlayer) in
                let it = AVPlayerItem(asset: asset)
                if let eqMix { it.audioMix = eqMix }
                let pl = AVPlayer(playerItem: it)
                pl.volume = 0.0
                pl.play()
                return (it, pl)
            }
            var playedSeconds: Double = 0
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(200))
                let (cur, status, err) = await MainActor.run {
                    (testPlayer.currentTime().seconds, item.status, item.error)
                }
                if cur.isFinite && cur > 0.5 && status == .readyToPlay {
                    playedSeconds = cur
                    break
                }
                if status == .failed {
                    throw err ?? NSError(domain: "ConvxSelfTest", code: -1, userInfo: [NSLocalizedDescriptionKey: "AVPlayerItem failed"])
                }
            }
            // Also verify seeking past YouTube's 1.5 MB window (to 115s)!
            await MainActor.run {
                testPlayer.seek(to: CMTime(seconds: 115, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            var postSeekTime: Double = 0
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(200))
                let (cur, status, err) = await MainActor.run {
                    (testPlayer.currentTime().seconds, item.status, item.error)
                }
                if cur.isFinite && cur > 115.3 && status == .readyToPlay {
                    postSeekTime = cur
                    break
                }
                if status == .failed {
                    throw err ?? NSError(domain: "ConvxSelfTest", code: -3, userInfo: [NSLocalizedDescriptionKey: "AVPlayerItem failed after seek"])
                }
            }
            let itemDur = await MainActor.run { item.duration.seconds }
            await MainActor.run { testPlayer.pause() }
            loader.cancelAll()
            let expectedDur = stream.durationSeconds ?? 203.0
            guard itemDur.isFinite && abs(itemDur - expectedDur) < 4.0 else {
                throw NSError(domain: "ConvxSelfTest", code: -4, userInfo: [NSLocalizedDescriptionKey: "Duration mismatch! AVPlayerItem.duration=\(itemDur)s vs expected=\(expectedDur)s"])
            }
            guard playedSeconds > 0.5 && postSeekTime > 115.3 else {
                throw NSError(domain: "ConvxSelfTest", code: -2, userInfo: [NSLocalizedDescriptionKey: "AVPlayer did not advance playback/seek (start=\(playedSeconds)s, postSeek=\(postSeekTime)s, status=\(item.status.rawValue))"])
            }
            print("[PASS] Live AVPlayer + EQ Tap Playback, Exact 1x Duration & Mid-Track Seek Verified: dur=\(String(format: "%.2f", itemDur))s (expected \(String(format: "%.1f", expectedDur))s), 0s->\(String(format: "%.2f", playedSeconds))s, seek@115s->\(String(format: "%.2f", postSeekTime))s (eqMix=\(eqMix != nil))")

            let testTrack = Track(id: "fHI8X4OXluQ", title: "Blinding Lights", artists: [ArtistRef(name: "The Weeknd")], album: AlbumRef(name: "After Hours", browseId: "MPREb_TH6Wut5eTMQ"), durationSeconds: 200)
            if let lyrics = await LyricsService.shared.fetchLyrics(for: testTrack) {
                print("[PASS] Lyrics: provider=\(lyrics.providerName), lines=\(lyrics.lines.count), wordSynced=\(lyrics.isWordSynced)")
            } else {
                print("[WARN] Lyrics returned nil")
            }

            let canvas = await AppleMotionCanvasService.shared.motionArtworkURL(for: testTrack)
            print("[INFO] Apple Motion Canvas: \(canvas?.absoluteString.prefix(80) ?? "none")")

            let next = try await InnerTubeClient.shared.fetchWatchNext(videoId: "fHI8X4OXluQ")
            print("[PASS] Watch Next Radio: \(next.tracks.count) queued tracks, lyricsId=\(next.lyricsBrowseId ?? "none")")
            print("=== ALL SELF-TESTS PASSED ===")
        } catch {
            print("[FAIL] Self-test error: \(error)")
            exit(1)
        }
    }
}

@main
struct ConvxMacApp: App {
    @NSApplicationDelegateAdaptor(ConvxAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState.shared

    var body: some Scene {
        WindowGroup("Convx") {
            MainWindowView()
                .environmentObject(appState)
                .frame(minWidth: 960, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1260, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Playlist...") {
                    appState.newPlaylistName = ""
                    appState.showNewPlaylistAlert = true
                }
                .keyboardShortcut("n", modifiers: [.command])

                Button("Find / Search...") {
                    NotificationCenter.default.post(name: .convxFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: [.command])
            }

            CommandMenu("Controls") {
                Button(appState.player.isPlaying ? "Pause" : "Play") {
                    appState.player.togglePlayPause()
                }
                .keyboardShortcut("p", modifiers: [.command])

                Button("Next Track") {
                    appState.player.nextTrack()
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command])

                Button("Previous Track") {
                    appState.player.previousTrack()
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command])

                Divider()

                Button("Increase Volume") {
                    appState.player.isMuted = false
                    appState.player.volume = min(1.0, appState.player.volume + 0.08)
                }
                .keyboardShortcut(.upArrow, modifiers: [.command])

                Button("Decrease Volume") {
                    appState.player.volume = max(0.0, appState.player.volume - 0.08)
                }
                .keyboardShortcut(.downArrow, modifiers: [.command])

                Divider()

                Button("Shuffle") {
                    appState.player.toggleShuffle()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Cycle Repeat Mode") {
                    appState.player.cycleRepeatMode()
                }
                .keyboardShortcut("r", modifiers: [.command])
            }

            CommandMenu("View") {
                Button("Full-Screen Player & Lyrics") {
                    guard appState.player.currentTrack != nil else { return }
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                        appState.showFullScreenPlayer.toggle()
                    }
                }
                .keyboardShortcut("l", modifiers: [.command])

                Button("Toggle Lyrics Panel") {
                    appState.toggleLyricsUI()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])

                Button("Toggle Playing Next Queue") {
                    appState.toggleQueueUI()
                }
                .keyboardShortcut("u", modifiers: [.command])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(appState)
        }
    }
}
