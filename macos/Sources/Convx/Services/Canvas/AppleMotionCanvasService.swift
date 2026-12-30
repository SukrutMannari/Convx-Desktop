import Foundation

// MARK: - Apple Music Motion Artwork (Animated Album Canvas) Provider
// Ported from Convx AppleMusicCanvasProvider.kt

public actor AppleMotionCanvasService {
    public static let shared = AppleMotionCanvasService()

    private let session: URLSession
    private var cachedToken: String?
    private var tokenExpiryEpoch: Double = 0
    private var canvasCache: [String: URL?] = [:]

    private let seedToken =
        "eyJhbGciOiJFUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6IldlYlBsYXlLaWQifQ" +
        ".eyJpc3MiOiJBTVBXZWJQbGF5IiwiaWF0IjoxNzc0NDU2MzgyLCJleHAiOjE3ODE3" +
        "MTM5ODIsInJvb3RfaHR0cHNfb3JpZ2luIjpbImFwcGxlLmNvbSJdfQ" +
        ".4n8qYF4qa18sL1E0G9A3qX35cD8wQ-IJcS9Bh8ZT8JV_yLBtVq46B-9-2ZS3EvWHuw3yK9BYFYAhAdTaDm38vQ"

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        self.session = URLSession(configuration: cfg)
    }

    public func motionArtworkURL(for track: Track) async -> URL? {
        let key = "\(track.title.lowercased())|\(track.primaryArtistName.lowercased())|\(track.album?.name.lowercased() ?? "")"
        if let cached = canvasCache[key] { return cached }

        let url = await searchAndResolveMotion(
            title: track.title,
            artist: track.primaryArtistName,
            album: track.album?.name
        )
        canvasCache[key] = url
        return url
    }

    private func searchAndResolveMotion(title: String, artist: String, album: String?) async -> URL? {
        let queryParts = [artist, album ?? title].filter { !$0.isEmpty }
        let query = queryParts.joined(separator: " ")
        guard !query.isEmpty else { return nil }

        var comps = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/us/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "types", value: "albums,songs"),
            URLQueryItem(name: "limit", value: "6"),
            URLQueryItem(name: "extend", value: "editorialVideo"),
            URLQueryItem(name: "include", value: "albums")
        ]

        guard let url = comps.url, let data = await authorizedGet(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [String: Any] else {
            return nil
        }

        // Check album results first, then song results
        for bucket in ["albums", "songs"] {
            guard let items = (results[bucket] as? [String: Any])?["data"] as? [[String: Any]] else { continue }
            for item in items {
                guard let attrs = item["attributes"] as? [String: Any] else { continue }
                let returnedArtist = (attrs["artistName"] as? String ?? "").lowercased()
                let wantedArtist = artist.lowercased()
                guard returnedArtist.contains(wantedArtist) || wantedArtist.contains(returnedArtist) else { continue }

                if let ev = attrs["editorialVideo"] as? [String: Any],
                   let hls = extractEditorialVideoURL(ev) {
                    return hls
                }
                if bucket == "songs",
                   let relAlbums = ((item["relationships"] as? [String: Any])?["albums"] as? [String: Any])?["data"] as? [[String: Any]],
                   let albumId = relAlbums.first?["id"] as? String,
                   !albumId.hasPrefix("pl.") {
                    if let hls = await fetchAlbumMotion(albumId: albumId) {
                        return hls
                    }
                }
            }
        }
        return nil
    }

    private func fetchAlbumMotion(albumId: String) async -> URL? {
        var comps = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/us/albums/\(albumId)")!
        comps.queryItems = [URLQueryItem(name: "extend", value: "editorialVideo")]
        guard let url = comps.url, let data = await authorizedGet(url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["data"] as? [[String: Any]])?.first,
              let attrs = first["attributes"] as? [String: Any],
              let ev = attrs["editorialVideo"] as? [String: Any] else {
            return nil
        }
        return extractEditorialVideoURL(ev)
    }

    private func extractEditorialVideoURL(_ ev: [String: Any]) -> URL? {
        for key in ["motionDetailSquare", "motionDetailRaw", "motionDetailTall", "motionDetailStatic"] {
            if let asset = ev[key] as? [String: Any] {
                for field in ["video", "videoUrl", "hlsUrl", "url"] {
                    if let str = asset[field] as? String, !str.isEmpty, let url = URL(string: str) {
                        return url
                    }
                }
            }
        }
        return nil
    }

    private func authorizedGet(_ url: URL) async -> Data? {
        let token = await activeToken(forceRefresh: false)
        if let res = await rawGet(url, token: token) {
            return res
        }
        let refreshed = await activeToken(forceRefresh: true)
        return await rawGet(url, token: refreshed)
    }

    private func rawGet(_ url: URL, token: String) async -> Data? {
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            return data
        } catch {
            return nil
        }
    }

    private func activeToken(forceRefresh: Bool) async -> String {
        let now = Date().timeIntervalSince1970
        if !forceRefresh, let tok = cachedToken, tokenExpiryEpoch > now + 3600 {
            return tok
        }
        if !forceRefresh, cachedToken == nil, let exp = jwtExp(seedToken), exp > now + 3600 {
            cachedToken = seedToken
            tokenExpiryEpoch = exp
            return seedToken
        }

        // Refresh live WebPlayKid JWT from music.apple.com/us/browse (same technique as Convx)
        if let browseURL = URL(string: "https://music.apple.com/us/browse"),
           let (htmlData, _) = try? await session.data(from: browseURL),
           let html = String(data: htmlData, encoding: .utf8),
           let scriptRegex = try? NSRegularExpression(pattern: #"<script[^>]+src="(/assets/index~[^"]*\.js)""#),
           let match = scriptRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let pathRange = Range(match.range(at: 1), in: html),
           let bundleURL = URL(string: "https://music.apple.com\(html[pathRange])"),
           let (jsData, _) = try? await session.data(from: bundleURL),
           let js = String(data: jsData, encoding: .utf8),
           let jwtRegex = try? NSRegularExpression(pattern: #"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#) {
            let matches = jwtRegex.matches(in: js, range: NSRange(js.startIndex..., in: js))
            for m in matches {
                if let r = Range(m.range, in: js) {
                    let cand = String(js[r])
                    if isWebPlayToken(cand), let exp = jwtExp(cand), exp > now {
                        cachedToken = cand
                        tokenExpiryEpoch = exp
                        return cand
                    }
                }
            }
        }
        return cachedToken ?? seedToken
    }

    private func isWebPlayToken(_ jwt: String) -> Bool {
        let parts = jwt.split(separator: ".")
        guard let head = parts.first, let decoded = decodeBase64URL(String(head)) else { return false }
        return decoded.contains("WebPlayKid")
    }

    private func jwtExp(_ jwt: String) -> Double? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2, let decoded = decodeBase64URL(String(parts[1])),
              let data = decoded.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (obj["exp"] as? NSNumber)?.doubleValue
    }

    private func decodeBase64URL(_ segment: String) -> String? {
        var s = segment.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 { s += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: s) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
