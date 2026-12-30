import Foundation

// MARK: - Offline Audio Download Manager (Zero-Ad M4A Downloads)

@MainActor
public final class DownloadManager: ObservableObject {
    public static let shared = DownloadManager()

    @Published public private(set) var activeProgress: [String: Double] = [:]
    @Published public private(set) var downloadedTrackIds: Set<String> = []
    @Published public private(set) var downloadErrors: [String: String] = [:]

    private let downloadsDirectory: URL
    private var activeTasks: [String: Task<Void, Never>] = [:]

    public init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.downloadsDirectory = appSupport.appendingPathComponent("Convx/Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        refreshDownloadedIndex()
    }

    public func refreshDownloadedIndex() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: downloadsDirectory, includingPropertiesForKeys: nil) else { return }
        var ids = Set<String>()
        for f in files where f.pathExtension == "m4a" {
            ids.insert(f.deletingPathExtension().lastPathComponent)
        }
        downloadedTrackIds = ids
    }

    public func localFileURL(for trackId: String) -> URL? {
        let file = downloadsDirectory.appendingPathComponent("\(trackId).m4a")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    public func isDownloaded(_ trackId: String) -> Bool {
        downloadedTrackIds.contains(trackId)
    }

    public func download(_ track: Track, quality: AudioQualityPreference = .high, onComplete: ((URL) -> Void)? = nil) {
        guard !track.isLocal else { return }
        if isDownloaded(track.id) || activeTasks[track.id] != nil { return }

        activeProgress[track.id] = 0.02
        downloadErrors.removeValue(forKey: track.id)

        let destURL = downloadsDirectory.appendingPathComponent("\(track.id).m4a")
        let tempURL = downloadsDirectory.appendingPathComponent("\(track.id).m4a.part")

        activeTasks[track.id] = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    self.activeTasks.removeValue(forKey: track.id)
                    self.activeProgress.removeValue(forKey: track.id)
                }
            }
            do {
                let stream = try await InnerTubeClient.shared.resolveAudioStream(videoId: track.id, quality: quality)
                let totalLen = stream.contentLength ?? 0
                try? FileManager.default.removeItem(at: tempURL)
                FileManager.default.createFile(atPath: tempURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: tempURL)
                defer { try? handle.close() }

                // Download in bounded 512 KB Range chunks so googlevideo.com never returns 403
                let chunkSize: Int64 = 524_288
                var pos: Int64 = 0
                var knownTotal = totalLen

                while true {
                    try Task.checkCancellation()
                    let end = knownTotal > 0 ? min(knownTotal - 1, pos + chunkSize - 1) : (pos + chunkSize - 1)
                    var req = URLRequest(url: stream.url, timeoutInterval: 30)
                    req.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
                    req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                    req.setValue("bytes=\(pos)-\(end)", forHTTPHeaderField: "Range")

                    let (data, response) = try await URLSession.shared.data(for: req)
                    guard let http = response as? HTTPURLResponse else {
                        throw URLError(.badServerResponse)
                    }
                    if http.statusCode == 416 && pos > 0 { break }
                    guard http.statusCode == 206 || http.statusCode == 200 else {
                        throw NSError(domain: "ConvxDownload", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)"])
                    }
                    if knownTotal <= 0, let cr = http.value(forHTTPHeaderField: "Content-Range"),
                       let totalStr = cr.components(separatedBy: "/").last,
                       let parsedTotal = Int64(totalStr), parsedTotal > 0 {
                        knownTotal = parsedTotal
                    }
                    if data.isEmpty { break }
                    let writeData = (pos == 0) ? RangedStreamResourceLoader.patchFragmentedMP4Header(data) : data
                    try handle.write(contentsOf: writeData)
                    pos += Int64(writeData.count)
                    if knownTotal > 0 {
                        let frac = min(0.99, Double(pos) / Double(knownTotal))
                        await MainActor.run { self.activeProgress[track.id] = frac }
                        if pos >= knownTotal { break }
                    } else if Int64(data.count) < chunkSize {
                        break
                    }
                }

                try? FileManager.default.removeItem(at: destURL)
                try FileManager.default.moveItem(at: tempURL, to: destURL)

                await MainActor.run {
                    self.downloadedTrackIds.insert(track.id)
                    onComplete?(destURL)
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                await MainActor.run {
                    self.downloadErrors[track.id] = error.localizedDescription
                }
            }
        }
    }

    public func deleteDownload(for trackId: String) {
        activeTasks[trackId]?.cancel()
        activeTasks.removeValue(forKey: trackId)
        activeProgress.removeValue(forKey: trackId)
        let file = downloadsDirectory.appendingPathComponent("\(trackId).m4a")
        try? FileManager.default.removeItem(at: file)
        downloadedTrackIds.remove(trackId)
    }

    public func totalDownloadSizeBytes() -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(at: downloadsDirectory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var sum: Int64 = 0
        for f in files where f.pathExtension == "m4a" {
            if let sz = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                sum += Int64(sz)
            }
        }
        return sum
    }

    public func clearAllDownloads() {
        for (_, task) in activeTasks { task.cancel() }
        activeTasks.removeAll()
        activeProgress.removeAll()
        if let files = try? FileManager.default.contentsOfDirectory(at: downloadsDirectory, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
        downloadedTrackIds.removeAll()
    }
}
