import Foundation
import AVFoundation
import UniformTypeIdentifiers

// MARK: - Chunked Ranged Stream Resource Loader (macOS port of Convx RangedUpstreamDataSource.kt)
// YouTube's googlevideo.com rejects open-ended AVPlayer HTTP requests with 403 Forbidden,
// requiring bounded byte-range requests (Range: bytes=start-end). This delegate serves AVURLAsset
// using bounded 512 KB chunks with an in-memory head cache for instant startup and seeking.

public final class RangedStreamResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    public let stream: ResolvedAudioStream
    public let delegateQueue: DispatchQueue

    private let session: URLSession
    private let chunkSize: Int64 = 512 * 1024 // 512 KB bounded chunks
    private var contentLength: Int64
    private var activeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let lock = NSLock()

    // Small cache of the initial header / moov bytes (0..256KB) so loadTracks + AVPlayer startup don't fetch twice
    private var headCache: Data?

    public init(stream: ResolvedAudioStream) {
        self.stream = stream
        self.contentLength = stream.contentLength ?? 0
        self.delegateQueue = DispatchQueue(label: "com.convx.ranged-loader.\(stream.videoId)", qos: .userInitiated)
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 45
        cfg.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: cfg)
        super.init()
    }

    public func makeAsset() -> AVURLAsset {
        let ext = stream.mimeType.contains("mp4") ? "m4a" : "mp4"
        let customURL = URL(string: "convx-stream://\(stream.videoId).\(ext)")!
        let asset = AVURLAsset(url: customURL)
        asset.resourceLoader.setDelegate(self, queue: delegateQueue)
        return asset
    }

    public func cancelAll() {
        lock.lock()
        let tasks = Array(activeTasks.values)
        activeTasks.removeAll()
        lock.unlock()
        for t in tasks { t.cancel() }
        session.invalidateAndCancel()
    }

    // MARK: - AVAssetResourceLoaderDelegate

    public func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        let reqId = ObjectIdentifier(loadingRequest)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.handle(loadingRequest: loadingRequest)
            self.removeTask(for: reqId)
        }
        lock.lock()
        activeTasks[reqId] = task
        lock.unlock()
        return true
    }

    public func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let reqId = ObjectIdentifier(loadingRequest)
        lock.lock()
        let task = activeTasks.removeValue(forKey: reqId)
        lock.unlock()
        task?.cancel()
    }

    private func removeTask(for id: ObjectIdentifier) {
        lock.lock()
        activeTasks.removeValue(forKey: id)
        lock.unlock()
    }

    private func handle(loadingRequest: AVAssetResourceLoadingRequest) async {
        // 1. Ensure we know exact contentLength
        if contentLength <= 0 {
            if let probed = await probeTotalLength() {
                contentLength = probed
            } else {
                loadingRequest.finishLoading(with: NSError(
                    domain: "ConvxRangedLoader",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Unable to determine audio stream length."]
                ))
                return
            }
        }

        // 2. Populate contentInformationRequest
        if let info = loadingRequest.contentInformationRequest {
            info.contentType = UTType.mpeg4Audio.identifier
            info.isByteRangeAccessSupported = true
            info.contentLength = contentLength
            if loadingRequest.dataRequest == nil {
                loadingRequest.finishLoading()
                return
            }
        }

        guard let dataReq = loadingRequest.dataRequest else {
            loadingRequest.finishLoading()
            return
        }

        let totalLen = contentLength
        var pos = dataReq.currentOffset
        let end: Int64
        if dataReq.requestsAllDataToEndOfResource {
            end = totalLen - 1
        } else {
            end = min(totalLen - 1, dataReq.requestedOffset + Int64(dataReq.requestedLength) - 1)
        }

        if pos > end || pos < 0 {
            loadingRequest.finishLoading()
            return
        }

        // 3. Serve from headCache if available for ultra-fast metadata & start
        if let cached = getHeadCache(), pos < Int64(cached.count) {
            let availEnd = min(end, Int64(cached.count) - 1)
            let slice = cached.subdata(in: Int(pos)..<(Int(availEnd) + 1))
            dataReq.respond(with: slice)
            pos = availEnd + 1
            if pos > end {
                loadingRequest.finishLoading()
                return
            }
        }

        // 4. Fetch remaining bytes in bounded chunks (Range: bytes=pos-chunkEnd)
        while pos <= end {
            if Task.isCancelled || loadingRequest.isCancelled { return }
            let chunkEnd = min(end, pos + chunkSize - 1)
            do {
                let data = try await fetchRange(start: pos, end: chunkEnd)
                if Task.isCancelled || loadingRequest.isCancelled { return }
                guard !data.isEmpty else {
                    loadingRequest.finishLoading()
                    return
                }
                if pos == 0 && getHeadCache() == nil {
                    setHeadCache(data)
                }
                dataReq.respond(with: data)
                pos += Int64(data.count)
            } catch {
                if !Task.isCancelled && !loadingRequest.isCancelled {
                    loadingRequest.finishLoading(with: error)
                }
                return
            }
        }

        if !Task.isCancelled && !loadingRequest.isCancelled {
            loadingRequest.finishLoading()
        }
    }

    private func probeTotalLength() async -> Int64? {
        var req = URLRequest(url: stream.url, timeoutInterval: 10)
        req.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            if !data.isEmpty { setHeadCache(data) }
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let totalStr = cr.components(separatedBy: "/").last,
               let total = Int64(totalStr), total > 0 {
                return total
            }
            if http.expectedContentLength > 0 {
                return http.expectedContentLength
            }
        } catch {}
        return nil
    }

    private func fetchRange(start: Int64, end: Int64) async throws -> Data {
        var lastErr: Error = NSError(domain: "ConvxRangedLoader", code: 403, userInfo: [NSLocalizedDescriptionKey: "Stream range request refused."])
        for attempt in 0..<3 {
            if Task.isCancelled { throw CancellationError() }
            var req = URLRequest(url: stream.url, timeoutInterval: 15)
            req.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { continue }
                if http.statusCode == 206 || http.statusCode == 200 {
                    return data
                }
                lastErr = NSError(
                    domain: "ConvxRangedLoader",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Audio stream returned HTTP \(http.statusCode)"]
                )
                if http.statusCode == 403 || http.statusCode == 404 {
                    throw lastErr
                }
            } catch {
                lastErr = error
            }
            if attempt < 2 {
                try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
            }
        }
        throw lastErr
    }

    private func getHeadCache() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return headCache
    }

    private func setHeadCache(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        if headCache == nil && data.count <= 1_048_576 {
            headCache = data
        }
    }
}
