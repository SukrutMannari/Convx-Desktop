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

        // 3. Always warm & patch the 64 KB head cache first so AVFoundation's initial 2-byte probe
        //    and moov parse ALWAYS see the spec-compliant patched fragmented MP4 header (fixes 2x duration!).
        if pos < 65_536 && getHeadCache() == nil {
            let headEnd = min(totalLen - 1, 65_535)
            do {
                let rawHead = try await fetchRange(start: 0, end: headEnd)
                if Task.isCancelled || loadingRequest.isCancelled { return }
                if !rawHead.isEmpty {
                    setHeadCache(Self.patchFragmentedMP4Header(rawHead))
                }
            } catch {
                if !Task.isCancelled && !loadingRequest.isCancelled {
                    loadingRequest.finishLoading(with: error)
                }
                return
            }
        }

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
                let rawData = try await fetchRange(start: pos, end: chunkEnd)
                if Task.isCancelled || loadingRequest.isCancelled { return }
                guard !rawData.isEmpty else {
                    loadingRequest.finishLoading()
                    return
                }
                let data = (pos == 0) ? Self.patchFragmentedMP4Header(rawData) : rawData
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
            if !data.isEmpty { setHeadCache(Self.patchFragmentedMP4Header(data)) }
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

    /// Fixes YouTube DASH fragmented MP4 (`mp4f`) 2x duration bug in Apple's AVFoundation.
    /// Per ISO/IEC 14496-12, when `moov` contains `mvex` (movie fragments), `mvhd`/`tkhd`/`mdhd`
    /// duration must be 0 because all samples live in `moof` boxes. YouTube writes the full track
    /// duration into both `moov` AND the `moof` fragments, causing AVFoundation to sum them (2x).
    /// Zeroing those fields in-place keeps identical byte offsets and yields exact 1x duration.
    public static func patchFragmentedMP4Header(_ data: Data) -> Data {
        guard data.count >= 32 else { return data }
        var bytes = [UInt8](data)
        let n = bytes.count

        func readU32(_ offset: Int) -> Int {
            (Int(bytes[offset]) << 24)
                | (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8)
                | Int(bytes[offset + 3])
        }
        func boxType(_ offset: Int) -> String {
            String(bytes: bytes[offset..<(offset + 4)], encoding: .isoLatin1) ?? ""
        }

        // Locate top-level `moov` box
        var moovStart = -1
        var moovEnd = -1
        var i = 0
        while i + 8 <= n {
            let sz = readU32(i)
            guard sz >= 8 && i + sz <= n else { break }
            if boxType(i + 4) == "moov" {
                moovStart = i + 8
                moovEnd = i + sz
                break
            }
            i += sz
        }
        guard moovStart >= 0 else { return data }

        // Only patch when `mvex` (movie extends / fragmented MP4) is present inside `moov`
        var hasMvex = false
        var j = moovStart
        while j + 8 <= moovEnd {
            let sz = readU32(j)
            guard sz >= 8 && j + sz <= moovEnd else { break }
            if boxType(j + 4) == "mvex" {
                hasMvex = true
                break
            }
            j += sz
        }
        guard hasMvex else { return data }

        func zeroDurations(from start: Int, to end: Int) {
            var p = start
            while p + 8 <= end {
                let sz = readU32(p)
                guard sz >= 8 && p + sz <= end else { break }
                let typ = boxType(p + 4)
                switch typ {
                case "mvhd", "mdhd":
                    let ver = bytes[p + 8]
                    if ver == 0 && p + 28 <= end {
                        for k in (p + 24)..<(p + 28) { bytes[k] = 0 }
                    } else if ver == 1 && p + 40 <= end {
                        for k in (p + 32)..<(p + 40) { bytes[k] = 0 }
                    }
                case "tkhd":
                    let ver = bytes[p + 8]
                    if ver == 0 && p + 32 <= end {
                        for k in (p + 28)..<(p + 32) { bytes[k] = 0 }
                    } else if ver == 1 && p + 44 <= end {
                        for k in (p + 36)..<(p + 44) { bytes[k] = 0 }
                    }
                case "trak", "mdia":
                    zeroDurations(from: p + 8, to: p + sz)
                default:
                    break
                }
                p += sz
            }
        }

        zeroDurations(from: moovStart, to: moovEnd)
        return Data(bytes)
    }
}
