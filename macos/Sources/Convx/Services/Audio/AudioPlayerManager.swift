import Foundation
import AVFoundation
import MediaPlayer
import AppKit
import Combine

// MARK: - Sleep Timer

public enum SleepTimerOption: Equatable, Sendable {
    case off
    case minutes(Int)
    case endOfTrack
}

// MARK: - Isolated High-Frequency Playback Clock
// Keeps 10Hz scrubber & synced-lyrics updates isolated to tiny leaf views so MainWindowView,
// sidebar, HomeView, TrackRowViews, and Liquid Glass surfaces NEVER re-render on time ticks!

@MainActor
public final class PlaybackClock: ObservableObject {
    public static let shared = PlaybackClock()

    @Published public var currentTime: Double = 0
    @Published public var duration: Double = 0
    @Published public var bufferedFraction: Double = 0
}

// MARK: - Core Ad-Free Audio Player Manager (AVPlayer + Crossfade + EQ + NowPlaying)

@MainActor
public final class AudioPlayerManager: ObservableObject {
    public static let shared = AudioPlayerManager()
    public let clock = PlaybackClock.shared

    // Playback State (low-frequency state only — never fires on 10Hz clock ticks!)
    @Published public private(set) var currentTrack: Track?
    @Published public private(set) var queue: [Track] = []
    @Published public private(set) var currentIndex: Int = -1
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var audioQualityBadge: String = "AAC 128k"
    @Published public private(set) var errorMessage: String?

    public var currentTime: Double {
        get { clock.currentTime }
        set { clock.currentTime = newValue }
    }
    public var duration: Double {
        get { clock.duration }
        set { clock.duration = newValue }
    }
    public var bufferedFraction: Double {
        get { clock.bufferedFraction }
        set { clock.bufferedFraction = newValue }
    }

    // Controls
    @Published public var volume: Float = 0.85 {
        didSet {
            if !isMuted { applyVolume() }
        }
    }
    @Published public var isMuted: Bool = false {
        didSet { applyVolume() }
    }
    @Published public var isShuffled: Bool = false
    @Published public var repeatMode: RepeatMode = .off
    @Published public var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying { primaryPlayer?.rate = playbackRate }
            updateNowPlayingInfo()
        }
    }

    // Sleep Timer
    @Published public private(set) var sleepTimerOption: SleepTimerOption = .off
    @Published public private(set) var sleepTimerRemaining: TimeInterval?

    // Visual State derived from Current Track
    @Published public private(set) var artworkImage: NSImage?
    @Published public private(set) var artworkPalette: ArtworkPalette = .fallback
    @Published public private(set) var waveformBars: [CGFloat] = []

    // Callbacks wired by LibraryStore / LyricsService
    public var onTrackStarted: ((Track) -> Void)?
    public var onTrackLikedToggle: ((Track) -> Void)?
    public var preferencesProvider: (() -> ConvxPreferences)?

    // Internal Dual-Player Engine for Crossfade
    private var primaryPlayer: AVPlayer?
    private var fadingPlayer: AVPlayer?
    private var primaryResourceLoader: RangedStreamResourceLoader?
    private var fadingResourceLoader: RangedStreamResourceLoader?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?
    private var crossfadeTimer: Timer?
    private var sleepTimer: Timer?
    private var isCrossfading = false
    private var didTriggerCrossfadeForCurrent = false
    private var originalQueueBeforeShuffle: [Track] = []
    private var isFetchingAutoplay = false

    public init() {
        setupRemoteCommands()
    }

    // MARK: - Queue & Playback Actions

    public func play(track: Track, in tracks: [Track]? = nil, startRadioIfSingle: Bool = true) {
        if let tracks, !tracks.isEmpty {
            let deduped = tracks
            originalQueueBeforeShuffle = deduped
            if isShuffled {
                var others = deduped.filter { $0.id != track.id }.shuffled()
                others.insert(track, at: 0)
                queue = others
                currentIndex = 0
            } else {
                queue = deduped
                currentIndex = deduped.firstIndex(where: { $0.id == track.id }) ?? 0
            }
        } else {
            originalQueueBeforeShuffle = [track]
            queue = [track]
            currentIndex = 0
            if startRadioIfSingle && !track.isLocal {
                appendRadioTracks(seedTrack: track)
            }
        }
        startTrack(at: currentIndex, crossfade: false)
    }

    public func playQueue(_ tracks: [Track], startingAt index: Int = 0, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        originalQueueBeforeShuffle = tracks
        isShuffled = shuffled
        if shuffled {
            queue = tracks.shuffled()
            currentIndex = 0
        } else {
            queue = tracks
            currentIndex = max(0, min(index, tracks.count - 1))
        }
        startTrack(at: currentIndex, crossfade: false)
    }

    public func jumpToQueueIndex(_ index: Int) {
        guard index >= 0 && index < queue.count else { return }
        currentIndex = index
        startTrack(at: currentIndex, crossfade: false)
    }

    public func playNext(_ track: Track) {
        if queue.isEmpty {
            play(track: track)
            return
        }
        let insertIndex = min(currentIndex + 1, queue.count)
        queue.insert(track, at: insertIndex)
    }

    public func addToQueue(_ track: Track) {
        if queue.isEmpty {
            play(track: track)
            return
        }
        queue.append(track)
    }

    public func removeFromQueue(at index: Int) {
        guard index >= 0 && index < queue.count else { return }
        if index == currentIndex {
            queue.remove(at: index)
            if queue.isEmpty {
                stop()
            } else {
                currentIndex = min(index, queue.count - 1)
                startTrack(at: currentIndex, crossfade: false)
            }
        } else {
            queue.remove(at: index)
            if index < currentIndex { currentIndex -= 1 }
        }
    }

    public func moveQueueItem(from source: IndexSet, to destination: Int) {
        let currentId = currentTrack?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let currentId, let newIdx = queue.firstIndex(where: { $0.id == currentId }) {
            currentIndex = newIdx
        }
    }

    public func clearUpNext() {
        guard currentIndex >= 0 && currentIndex < queue.count else { return }
        queue = Array(queue.prefix(currentIndex + 1))
    }

    public func togglePlayPause() {
        guard currentTrack != nil else {
            if !queue.isEmpty { startTrack(at: max(0, currentIndex), crossfade: false) }
            return
        }
        if isPlaying {
            primaryPlayer?.pause()
            isPlaying = false
        } else {
            primaryPlayer?.playImmediately(atRate: playbackRate)
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    public func stop() {
        loadTask?.cancel()
        stopCrossfade()
        detachObservers()
        primaryPlayer?.pause()
        primaryPlayer = nil
        primaryResourceLoader?.cancelAll()
        primaryResourceLoader = nil
        isPlaying = false
        isLoading = false
        currentTime = 0
        duration = 0
        currentTrack = nil
        currentIndex = -1
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    public func nextTrack(fromAutoEnd: Bool = false) {
        if fromAutoEnd && sleepTimerOption == .endOfTrack {
            cancelSleepTimer()
            primaryPlayer?.pause()
            isPlaying = false
            updateNowPlayingInfo()
            return
        }
        if fromAutoEnd && repeatMode == .one {
            seek(to: 0)
            primaryPlayer?.playImmediately(atRate: playbackRate)
            isPlaying = true
            return
        }
        if currentIndex + 1 < queue.count {
            currentIndex += 1
            startTrack(at: currentIndex, crossfade: fromAutoEnd && effectiveCrossfade > 0)
        } else if repeatMode == .all && !queue.isEmpty {
            currentIndex = 0
            startTrack(at: currentIndex, crossfade: fromAutoEnd && effectiveCrossfade > 0)
        } else if let cur = currentTrack, (preferencesProvider?().autoplayRadio ?? true), !cur.isLocal {
            appendRadioTracks(seedTrack: cur, autoAdvanceWhenReady: true)
        } else {
            isPlaying = false
            updateNowPlayingInfo()
        }
    }

    public func previousTrack() {
        if currentTime > 3.5 {
            seek(to: 0)
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
            startTrack(at: currentIndex, crossfade: false)
        } else if repeatMode == .all && !queue.isEmpty {
            currentIndex = queue.count - 1
            startTrack(at: currentIndex, crossfade: false)
        } else {
            seek(to: 0)
        }
    }

    public func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, max(duration, 0.1)))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        currentTime = clamped
        primaryPlayer?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlayingInfo()
    }

    public func toggleShuffle() {
        isShuffled.toggle()
        guard let current = currentTrack else { return }
        if isShuffled {
            originalQueueBeforeShuffle = queue
            var rest = queue.filter { $0.id != current.id }.shuffled()
            rest.insert(current, at: 0)
            queue = rest
            currentIndex = 0
        } else {
            if !originalQueueBeforeShuffle.isEmpty {
                queue = originalQueueBeforeShuffle
                currentIndex = queue.firstIndex(where: { $0.id == current.id }) ?? 0
            }
        }
    }

    public func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    // MARK: - Sleep Timer

    public func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerOption = option

        switch option {
        case .off:
            sleepTimerRemaining = nil
        case .endOfTrack:
            sleepTimerRemaining = nil
        case .minutes(let mins):
            let endDate = Date().addingTimeInterval(TimeInterval(mins * 60))
            sleepTimerRemaining = TimeInterval(mins * 60)
            sleepTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let rem = endDate.timeIntervalSinceNow
                    if rem <= 0 {
                        self.cancelSleepTimer()
                        self.primaryPlayer?.pause()
                        self.isPlaying = false
                        self.updateNowPlayingInfo()
                    } else {
                        self.sleepTimerRemaining = rem
                    }
                }
            }
        }
    }

    public func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerOption = .off
        sleepTimerRemaining = nil
    }

    // MARK: - Core Track Loading & Crossfade Engine

    private var effectiveCrossfade: Double {
        let secs = preferencesProvider?().crossfadeSeconds ?? 0
        return max(0, min(12, secs))
    }

    private func startTrack(at index: Int, crossfade: Bool) {
        guard index >= 0 && index < queue.count else { return }
        let track = queue[index]

        loadTask?.cancel()
        didTriggerCrossfadeForCurrent = false
        errorMessage = nil
        currentTrack = track
        currentTime = 0
        duration = Double(track.durationSeconds ?? 0)
        bufferedFraction = 0
        isLoading = true
        waveformBars = Self.generateWaveform(seed: track.id, count: 64)
        loadArtwork(for: track)
        onTrackStarted?(track)

        let quality = preferencesProvider?().audioQuality ?? .auto
        let speed = Float(preferencesProvider?().playbackSpeed ?? 1.0)
        self.playbackRate = speed

        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let asset: AVURLAsset
                let qualityLabel: String
                var streamLoader: RangedStreamResourceLoader?

                if let localPath = track.localFileURL {
                    let url = URL(fileURLWithPath: localPath)
                    asset = AVURLAsset(url: url)
                    qualityLabel = url.pathExtension.uppercased()
                } else if let offlineURL = DownloadManager.shared.localFileURL(for: track.id) {
                    asset = AVURLAsset(url: offlineURL)
                    qualityLabel = "OFFLINE M4A"
                } else {
                    let stream = try await InnerTubeClient.shared.resolveAudioStream(videoId: track.id, quality: quality)
                    guard !Task.isCancelled else { return }
                    if stream.isHLS {
                        let options: [String: Any] = [
                            "AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": stream.userAgent]
                        ]
                        asset = AVURLAsset(url: stream.url, options: options)
                    } else {
                        // Use Convx's bounded Range resource loader so googlevideo.com never returns 403
                        let loader = RangedStreamResourceLoader(stream: stream)
                        streamLoader = loader
                        asset = loader.makeAsset()
                    }
                    qualityLabel = stream.qualityLabel
                    if let d = stream.durationSeconds, d > 0 {
                        await MainActor.run { self.duration = d }
                    }
                }

                guard !Task.isCancelled else {
                    streamLoader?.cancelAll()
                    return
                }
                let item = AVPlayerItem(asset: asset)
                item.preferredForwardBufferDuration = 12

                // Attach real-time 10-band EQ tap
                if let audioMix = await EqualizerAudioMixBuilder.makeAudioMix(for: asset) {
                    item.audioMix = audioMix
                }

                guard !Task.isCancelled else {
                    streamLoader?.cancelAll()
                    return
                }
                let retainedLoader = streamLoader
                await MainActor.run {
                    self.audioQualityBadge = qualityLabel
                    self.activatePlayerItem(
                        item,
                        loader: retainedLoader,
                        for: track,
                        crossfadeDuration: crossfade ? self.effectiveCrossfade : 0
                    )
                }

                // Pre-warm next track URL in background
                self.prewarmNextTrack()
                // Top up autoplay queue when nearing end
                if index >= self.queue.count - 2, (self.preferencesProvider?().autoplayRadio ?? true), !track.isLocal {
                    self.appendRadioTracks(seedTrack: track)
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.isLoading = false
                    self.isPlaying = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func activatePlayerItem(_ item: AVPlayerItem, loader: RangedStreamResourceLoader?, for track: Track, crossfadeDuration: Double) {
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.automaticallyWaitsToMinimizeStalling = true

        if crossfadeDuration > 0.2, let oldPlayer = primaryPlayer, isPlaying {
            stopCrossfade()
            detachObservers()
            fadingPlayer = oldPlayer
            fadingResourceLoader = primaryResourceLoader
            primaryPlayer = newPlayer
            primaryResourceLoader = loader
            let targetVol = isMuted ? 0 : volume
            newPlayer.volume = 0.0
            newPlayer.playImmediately(atRate: playbackRate)
            isPlaying = true
            isLoading = false
            attachObservers(to: newPlayer, item: item)

            isCrossfading = true
            let start = Date()
            let oldStartVol = oldPlayer.volume
            crossfadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] timer in
                Task { @MainActor in
                    guard let self else { timer.invalidate(); return }
                    let progress = min(1.0, Date().timeIntervalSince(start) / crossfadeDuration)
                    let fadeIn = Float(sin(progress * .pi / 2.0))
                    let fadeOut = Float(cos(progress * .pi / 2.0))
                    self.primaryPlayer?.volume = (self.isMuted ? 0 : self.volume) * fadeIn
                    self.fadingPlayer?.volume = oldStartVol * fadeOut
                    if progress >= 1.0 {
                        self.stopCrossfade()
                        self.primaryPlayer?.volume = self.isMuted ? 0 : targetVol
                    }
                }
            }
        } else {
            stopCrossfade()
            detachObservers()
            primaryPlayer?.pause()
            primaryResourceLoader?.cancelAll()
            primaryPlayer = newPlayer
            primaryResourceLoader = loader
            applyVolume()
            newPlayer.playImmediately(atRate: playbackRate)
            isPlaying = true
            isLoading = false
            attachObservers(to: newPlayer, item: item)
        }

        updateNowPlayingInfo()
    }

    private func stopCrossfade() {
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        fadingPlayer?.pause()
        fadingPlayer = nil
        fadingResourceLoader?.cancelAll()
        fadingResourceLoader = nil
        isCrossfading = false
    }

    private func attachObservers(to player: AVPlayer, item: AVPlayerItem) {
        let interval = CMTime(seconds: 0.1, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            Task { @MainActor in
                guard let self else { return }
                let secs = cmTime.seconds
                if secs.isFinite && secs >= 0 {
                    self.currentTime = secs
                }
                if let dur = player.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
                    self.duration = dur
                }
                if let loaded = player.currentItem?.loadedTimeRanges.first?.timeRangeValue, self.duration > 0 {
                    let end = CMTimeGetSeconds(loaded.start) + CMTimeGetSeconds(loaded.duration)
                    self.bufferedFraction = min(1.0, max(0.0, end / self.duration))
                }
                // Crossfade early trigger
                let cf = self.effectiveCrossfade
                if cf > 0.5,
                   !self.didTriggerCrossfadeForCurrent,
                   self.duration > cf + 4.0,
                   (self.duration - self.currentTime) <= cf,
                   self.isPlaying,
                   self.repeatMode != .one,
                   self.currentIndex + 1 < self.queue.count {
                    self.didTriggerCrossfadeForCurrent = true
                    self.nextTrack(fromAutoEnd: true)
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.didTriggerCrossfadeForCurrent else { return }
                self.nextTrack(fromAutoEnd: true)
            }
        }

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self else { return }
                if observed.status == .failed {
                    self.isLoading = false
                    self.isPlaying = false
                    let errMsg = observed.error?.localizedDescription ?? "Playback failed"
                    self.errorMessage = errMsg
                    if let track = self.currentTrack {
                        Task { await InnerTubeClient.shared.invalidateStreamCache(for: track.id) }
                    }
                } else if observed.status == .readyToPlay {
                    self.isLoading = false
                    if let dur = observed.duration.seconds as Double?, dur.isFinite && dur > 0 {
                        self.duration = dur
                    }
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func detachObservers() {
        if let obs = timeObserver {
            primaryPlayer?.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let endObs = endObserver {
            NotificationCenter.default.removeObserver(endObs)
            endObserver = nil
        }
        statusObservation?.invalidate()
        statusObservation = nil
    }

    private func applyVolume() {
        let v = isMuted ? 0.0 : max(0.0, min(1.0, volume))
        primaryPlayer?.volume = v
    }

    private func prewarmNextTrack() {
        prewarmTask?.cancel()
        guard currentIndex + 1 < queue.count else { return }
        let next = queue[currentIndex + 1]
        guard !next.isLocal && !DownloadManager.shared.isDownloaded(next.id) else { return }
        let quality = preferencesProvider?().audioQuality ?? .auto
        prewarmTask = Task.detached(priority: .utility) {
            _ = try? await InnerTubeClient.shared.resolveAudioStream(videoId: next.id, quality: quality)
        }
    }

    public func appendRadioTracks(seedTrack: Track, autoAdvanceWhenReady: Bool = false) {
        guard !isFetchingAutoplay, !seedTrack.isLocal else { return }
        isFetchingAutoplay = true
        Task {
            defer { Task { @MainActor in self.isFetchingAutoplay = false } }
            do {
                let nextRes = try await InnerTubeClient.shared.fetchWatchNext(videoId: seedTrack.id)
                let existingIds = Set(self.queue.map(\.id))
                let fresh = nextRes.tracks.filter { !existingIds.contains($0.id) }
                await MainActor.run {
                    guard !fresh.isEmpty else { return }
                    self.queue.append(contentsOf: fresh)
                    if autoAdvanceWhenReady && self.currentIndex + 1 < self.queue.count {
                        self.currentIndex += 1
                        self.startTrack(at: self.currentIndex, crossfade: false)
                    }
                }
            } catch {
                // Radio expansion is best-effort
            }
        }
    }

    // MARK: - Artwork & Palette Loading

    private func loadArtwork(for track: Track) {
        Task {
            var loaded: NSImage?
            if let localPath = track.localFileURL {
                let asset = AVURLAsset(url: URL(fileURLWithPath: localPath))
                if let metadata = try? await asset.load(.commonMetadata) {
                    for item in metadata where item.commonKey == .commonKeyArtwork {
                        if let data = try? await item.load(.dataValue), let img = NSImage(data: data) {
                            loaded = img
                            break
                        }
                    }
                }
            } else if let url = track.highResArtworkURL {
                loaded = await ArtworkImageLoader.shared.image(for: url, maxPixelSize: 800)
            }

            let palette: ArtworkPalette
            if let img = loaded {
                palette = await ArtworkColorExtractor.shared.palette(for: img, key: track.id)
            } else {
                palette = .fallback
            }

            await MainActor.run {
                guard self.currentTrack?.id == track.id else { return }
                self.artworkImage = loaded
                self.artworkPalette = palette
                self.updateNowPlayingInfo()
            }
        }
    }

    // MARK: - macOS Control Center / Media Keys (MPNowPlayingInfoCenter & MPRemoteCommandCenter)

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.isPlaying { self.togglePlayPause() }
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying { self.togglePlayPause() }
            }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextTrack() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: posEvent.positionTime) }
            return .success
        }
    }

    public func updateNowPlayingInfo() {
        guard let track = currentTrack else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistDisplay,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playbackRate)
        ]
        if let album = track.album?.name {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if let img = artworkImage {
            let artwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private static func generateWaveform(seed: String, count: Int) -> [CGFloat] {
        var hash: UInt64 = 14695981039346656037
        for b in seed.utf8 {
            hash ^= UInt64(b)
            hash &*= 1099511628211
        }
        var bars: [CGFloat] = []
        bars.reserveCapacity(count)
        for i in 0..<count {
            hash ^= hash >> 12
            hash ^= hash << 25
            hash ^= hash >> 27
            let norm = Double(hash % 1000) / 1000.0
            let envelope = sin(Double(i) / Double(count) * .pi) * 0.45 + 0.55
            bars.append(CGFloat(max(0.18, min(1.0, (0.28 + norm * 0.72) * envelope))))
        }
        return bars
    }
}
