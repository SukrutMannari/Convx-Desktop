import Foundation
import WebKit
import AppKit

// MARK: - Shared Persistent WKWebsiteDataStore for Spotify (Keeps OAuth/Cookies Rock-Solid)

@MainActor
public enum SpotifyWebStore {
    public static let storeUUID = UUID(uuidString: "C0FA5907-5907-4C0A-B101-59071F700001")!
    public static let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    public static var dataStore: WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: storeUUID)
    }

    public static func clearAllCookies() async {
        let store = dataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, for: records)
    }
}

// MARK: - Spotify Non-Premium Pathfinder GraphQL + REST Fallback Client
// Ported from Convx Spotify.kt, SpotifyAuth.kt, SpotifyHashProvider.kt, SpotifyHomeFeed.kt, SpotifyCanvas.kt

public enum SpotifyServiceError: LocalizedError {
    case notAuthenticated
    case unauthorized
    case rateLimited
    case httpError(Int, String)
    case tokenHarvestTimeout
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated: return "Not connected to Spotify."
        case .unauthorized: return "Spotify session expired. Please reconnect."
        case .rateLimited: return "Spotify rate limited the request. Try again in a moment."
        case .httpError(let code, let msg): return "Spotify error (\(code)): \(msg)"
        case .tokenHarvestTimeout: return "Spotify did not finish issuing a web token in time. Try reconnecting in the Spotify tab."
        case .invalidResponse: return "Could not decode Spotify response."
        }
    }
}

public actor SpotifyService {
    public static let shared = SpotifyService()

    private let gqlURL = URL(string: "https://api-partner.spotify.com/pathfinder/v2/query")!
    private let restBase = "https://api.spotify.com/v1"
    private let clientTokenURL = URL(string: "https://clienttoken.spotify.com/v1/clienttoken")!
    private let webUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private let homeVisitorId = UUID().uuidString.replacingOccurrences(of: "-", with: "")

    private let session: URLSession
    private var accessToken: String?
    private var clientId: String = ""

    // Updated live persisted query SHA-256 hashes (verified against open.spotify.com web-player bundle, auto-refreshed on rotation)
    private var hashes: [String: String] = [
        "profileAttributes": "08ffb4730af3746e04a8301396f20875dbbce10c75243803091a9274eacc8ac0",
        "libraryV3": "83c39c86ce0bd2f045ba068154ef1bf7a75483951fa1c7f1bf28a77b9540f38c",
        "fetchPlaylist": "5c94045b048151be305a86df3e5c339309cbe07082e2f7975dbf14b055b06e6b",
        "fetchLibraryTracks": "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240",
        "home": "b15801631eddd11480e2ffff75f2e7e68678c3f2fa4e9893829ee6b7dff1ff0b",
        "searchDesktop": "4801118d4a100f756e833d33984436a3899cff359c532f8fd3aaf174b60b3b49"
    ]
    private var lastHashRefresh: Date = .distantPast

    private var cachedClientToken: (clientId: String, token: String, version: String, expiresAt: Date)?
    private var matchedTrackCache: [String: Track] = [:]

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 35
        self.session = URLSession(configuration: cfg)
    }

    public func configure(accessToken: String?, clientId: String?) {
        self.accessToken = accessToken?.isEmpty == true ? nil : accessToken
        self.clientId = clientId ?? ""
    }

    // MARK: - Profile (Pathfinder GraphQL + REST Fallback)

    public func fetchProfile() async throws -> SpotifyUserProfile {
        do {
            let json = try await graphqlPost(operationName: "profileAttributes", variables: [:])
            if let profile = dict(dict(dict(json["data"])?["me"])?["profile"]) {
                let uri = (profile["uri"] as? String) ?? ""
                let id = uri.components(separatedBy: ":").last ?? uri
                let name = (profile["name"] as? String) ?? "Spotify User"
                let avatar = bestImage(dict(profile["avatar"])?["sources"])
                return SpotifyUserProfile(id: id, displayName: name, avatarURL: avatar)
            }
        } catch SpotifyServiceError.unauthorized {
            throw SpotifyServiceError.unauthorized
        } catch {
            // Fall through to REST API
        }

        let json = try await restGet(path: "/me")
        let id = (json["id"] as? String) ?? ""
        let name = (json["display_name"] as? String) ?? id
        let avatar = bestImage(json["images"])
        return SpotifyUserProfile(id: id, displayName: name.isEmpty ? "Spotify User" : name, avatarURL: avatar)
    }

    // MARK: - Spotify Home Feed (Daily Mixes, Discover Weekly, Made For You)

    public func fetchHomeFeed() async throws -> [SpotifyHomeShelf] {
        let tz = TimeZone.current.identifier
        let lang = Locale.preferredLanguages.first ?? "en"
        let vars: [String: Any] = [
            "homeEndUserIntegration": "INTEGRATION_WEB_PLAYER",
            "timeZone": tz.isEmpty ? "UTC" : tz,
            "sp_t": homeVisitorId,
            "facet": "",
            "sectionItemsLimit": 12,
            "includeEpisodeContentRatingsV2": true
        ]
        let json = try await graphqlPost(
            operationName: "home",
            variables: vars,
            extraHeaders: ["accept-language": lang]
        )
        let sections = array(dict(dict(dict(dict(json["data"])?["home"])?["sectionContainer"])?["sections"])?["items"]) ?? []

        var shelves: [SpotifyHomeShelf] = []
        for entry in sections {
            guard let sec = dict(entry),
                  let data = dict(sec["data"]),
                  let title = dict(data["title"])?["transformedLabel"] as? String,
                  !title.isEmpty else { continue }
            let rawItems = array(dict(sec["sectionItems"])?["items"]) ?? []
            var items: [SpotifyHomeItem] = []
            for r in rawItems {
                guard let rDict = dict(r),
                      let uri = rDict["uri"] as? String, !uri.isEmpty,
                      let cData = dict(dict(rDict["content"])?["data"]),
                      let typeName = cData["__typename"] as? String else { continue }
                switch typeName {
                case "Playlist":
                    let name = (cData["name"] as? String) ?? ""
                    guard !name.isEmpty else { continue }
                    let firstImg = array(dict(cData["images"])?["items"])?.first
                    let art = bestImage(dict(firstImg)?["sources"])
                    items.append(SpotifyHomeItem(uri: uri, kind: .playlist, title: name, artworkURL: art))
                case "Album":
                    let name = (cData["name"] as? String) ?? ""
                    guard !name.isEmpty else { continue }
                    let art = bestImage(dict(cData["coverArt"])?["sources"])
                    items.append(SpotifyHomeItem(uri: uri, kind: .album, title: name, artworkURL: art))
                case "Artist":
                    let name = (dict(cData["profile"])?["name"] as? String) ?? ""
                    guard !name.isEmpty else { continue }
                    let art = bestImage(dict(dict(cData["visuals"])?["avatarImage"])?["sources"])
                    items.append(SpotifyHomeItem(uri: uri, kind: .artist, title: name, artworkURL: art))
                default:
                    continue
                }
            }
            if !items.isEmpty {
                shelves.append(SpotifyHomeShelf(title: title, items: items))
            }
        }
        return shelves
    }

    // MARK: - Playlists (Pathfinder libraryV3 + REST Fallback)

    public func fetchAllPlaylists() async throws -> [SpotifyPlaylistModel] {
        if let gqlPlaylists = try? await fetchPlaylistsViaGraphQL(), !gqlPlaylists.isEmpty {
            return gqlPlaylists
        }
        return try await fetchPlaylistsViaREST()
    }

    private func fetchPlaylistsViaGraphQL() async throws -> [SpotifyPlaylistModel] {
        var all: [SpotifyPlaylistModel] = []
        var offset = 0
        let limit = 50
        while offset < 500 {
            let vars: [String: Any] = [
                "filters": ["Playlists"],
                "order": NSNull(),
                "textFilter": "",
                "features": ["LIKED_SONGS", "YOUR_EPISODES_V2", "PRERELEASES", "EVENTS"],
                "limit": limit,
                "offset": offset,
                "flatten": true,
                "expandedFolders": [String](),
                "folderUri": NSNull(),
                "includeFoldersWhenFlattening": false
            ]
            let json = try await graphqlPost(operationName: "libraryV3", variables: vars)
            guard let lib = dict(dict(dict(json["data"])?["me"])?["libraryV3"]) else { break }
            let total = (lib["totalCount"] as? Int) ?? 0
            let rawItems = array(lib["items"]) ?? []
            if rawItems.isEmpty { break }

            for item in rawItems {
                guard let wrapper = dict(dict(item)?["item"]),
                      (wrapper["__typename"] as? String) == "PlaylistResponseWrapper",
                      let data = dict(wrapper["data"]),
                      (data["__typename"] as? String) == "Playlist",
                      let uri = wrapper["_uri"] as? String else { continue }
                let pid = uri.components(separatedBy: ":").last ?? uri
                let name = (data["name"] as? String) ?? "Playlist"
                let desc = data["description"] as? String
                let ownerName = dict(dict(data["ownerV2"])?["data"])?["name"] as? String
                let count = (dict(data["content"])?["totalCount"] as? Int)
                    ?? (dict(data["tracks"])?["totalCount"] as? Int)
                    ?? (data["totalCount"] as? Int)
                let firstImg = array(dict(data["images"])?["items"])?.first
                let art = bestImage(dict(firstImg)?["sources"])
                all.append(SpotifyPlaylistModel(
                    id: pid,
                    name: name,
                    description: desc,
                    ownerName: ownerName,
                    trackCount: count,
                    artworkURL: art
                ))
            }
            offset += rawItems.count
            if offset >= total || rawItems.count < limit { break }
        }
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }
    }

    private func fetchPlaylistsViaREST() async throws -> [SpotifyPlaylistModel] {
        var all: [SpotifyPlaylistModel] = []
        var offset = 0
        let limit = 50
        while offset < 500 {
            let json = try await restGet(path: "/me/playlists?limit=\(limit)&offset=\(offset)")
            let items = array(json["items"]) ?? []
            if items.isEmpty { break }
            for entry in items {
                guard let d = dict(entry), let id = d["id"] as? String else { continue }
                let name = (d["name"] as? String) ?? "Playlist"
                let desc = d["description"] as? String
                let owner = dict(d["owner"])?["display_name"] as? String
                let count = dict(d["tracks"])?["total"] as? Int
                let art = bestImage(d["images"])
                all.append(SpotifyPlaylistModel(
                    id: id, name: name, description: desc, ownerName: owner, trackCount: count, artworkURL: art
                ))
            }
            let total = (json["total"] as? Int) ?? all.count
            offset += items.count
            if offset >= total || items.count < limit { break }
        }
        return all
    }

    // MARK: - Liked Songs (Pathfinder + REST Fallback)

    public func fetchLikedSongsCount() async throws -> Int {
        if let (_, total) = try? await fetchLikedSongsPageGQL(limit: 1, offset: 0) {
            return total
        }
        let json = try await restGet(path: "/me/tracks?limit=1&offset=0")
        return (json["total"] as? Int) ?? 0
    }

    public func fetchAllLikedSongs(maxTracks: Int = 500) async throws -> [SpotifyTrackModel] {
        if let gql = try? await fetchAllLikedSongsGQL(maxTracks: maxTracks), !gql.isEmpty {
            return gql
        }
        var all: [SpotifyTrackModel] = []
        var offset = 0
        let limit = 50
        while offset < maxTracks {
            let json = try await restGet(path: "/me/tracks?limit=\(limit)&offset=\(offset)")
            let items = array(json["items"]) ?? []
            if items.isEmpty { break }
            for entry in items {
                if let tObj = dict(dict(entry)?["track"]), let t = parseRESTTrack(tObj) {
                    all.append(t)
                }
            }
            let total = (json["total"] as? Int) ?? all.count
            offset += items.count
            if offset >= total || items.count < limit { break }
        }
        return all
    }

    private func fetchAllLikedSongsGQL(maxTracks: Int) async throws -> [SpotifyTrackModel] {
        var all: [SpotifyTrackModel] = []
        var offset = 0
        let limit = 50
        while offset < maxTracks {
            let (page, total) = try await fetchLikedSongsPageGQL(limit: limit, offset: offset)
            if page.isEmpty { break }
            all.append(contentsOf: page)
            offset += page.count
            if offset >= total || page.count < limit { break }
        }
        return all
    }

    private func fetchLikedSongsPageGQL(limit: Int, offset: Int) async throws -> ([SpotifyTrackModel], Int) {
        let vars: [String: Any] = ["offset": offset, "limit": limit]
        let json = try await graphqlPost(operationName: "fetchLibraryTracks", variables: vars)
        guard let tracksObj = dict(dict(dict(dict(json["data"])?["me"])?["library"])?["tracks"]) else {
            throw SpotifyServiceError.invalidResponse
        }
        let total = (tracksObj["totalCount"] as? Int) ?? 0
        let items = array(tracksObj["items"]) ?? []
        let parsed: [SpotifyTrackModel] = items.compactMap { entry in
            guard let wrapper = dict(dict(entry)?["track"]),
                  let data = dict(wrapper["data"]) else { return nil }
            let uri = (wrapper["_uri"] as? String) ?? (wrapper["uri"] as? String)
            return parseTrack(data, uriOverride: uri)
        }
        return (parsed, total)
    }

    // MARK: - Playlist Tracks (Pathfinder + REST Fallback)

    public func fetchPlaylistTracks(playlistId: String, maxTracks: Int = 500) async throws -> (name: String?, artworkURL: String?, tracks: [SpotifyTrackModel]) {
        if let gql = try? await fetchPlaylistTracksGQL(playlistId: playlistId, maxTracks: maxTracks), !gql.tracks.isEmpty {
            return gql
        }
        // REST fallback
        let meta = try await restGet(path: "/playlists/\(playlistId)?fields=name,images")
        let pName = meta["name"] as? String
        let pArt = bestImage(meta["images"])
        var all: [SpotifyTrackModel] = []
        var offset = 0
        let limit = 100
        while offset < maxTracks {
            let json = try await restGet(path: "/playlists/\(playlistId)/tracks?limit=\(limit)&offset=\(offset)")
            let items = array(json["items"]) ?? []
            if items.isEmpty { break }
            for entry in items {
                if let tObj = dict(dict(entry)?["track"]), let t = parseRESTTrack(tObj) {
                    all.append(t)
                }
            }
            let total = (json["total"] as? Int) ?? all.count
            offset += items.count
            if offset >= total || items.count < limit { break }
        }
        return (pName, pArt, all)
    }

    private func fetchPlaylistTracksGQL(playlistId: String, maxTracks: Int) async throws -> (name: String?, artworkURL: String?, tracks: [SpotifyTrackModel]) {
        var all: [SpotifyTrackModel] = []
        var offset = 0
        let limit = 100
        var playlistName: String?
        var playlistArt: String?

        while offset < maxTracks {
            let vars: [String: Any] = [
                "uri": "spotify:playlist:\(playlistId)",
                "offset": offset,
                "limit": limit,
                "enableWatchFeedEntrypoint": false
            ]
            let json = try await graphqlPost(operationName: "fetchPlaylist", variables: vars)
            guard let pv2 = dict(dict(json["data"])?["playlistV2"]),
                  let content = dict(pv2["content"]) else {
                throw SpotifyServiceError.invalidResponse
            }
            if playlistName == nil {
                playlistName = pv2["name"] as? String
                let firstImg = array(dict(pv2["images"])?["items"])?.first
                playlistArt = bestImage(dict(firstImg)?["sources"])
            }
            let total = (content["totalCount"] as? Int) ?? 0
            let items = array(content["items"]) ?? []
            if items.isEmpty { break }

            for elem in items {
                guard let itemV2 = dict(dict(elem)?["itemV2"]),
                      let data = dict(itemV2["data"]) else { continue }
                let uri = (itemV2["_uri"] as? String) ?? (itemV2["uri"] as? String)
                if let track = parseTrack(data, uriOverride: uri) {
                    all.append(track)
                }
            }
            offset += items.count
            if offset >= total || items.count < limit { break }
        }
        return (playlistName, playlistArt, all)
    }

    // MARK: - Match Spotify Track to Ad-Free YouTube Music Track

    public func matchToYouTubeTrack(_ spTrack: SpotifyTrackModel) async -> Track? {
        if let hit = matchedTrackCache[spTrack.id] { return hit }

        let primaryArtist = spTrack.artists.first ?? ""
        let query = "\(spTrack.title) \(primaryArtist)".trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return nil }

        guard let results = try? await InnerTubeClient.shared.search(query: query, scope: .songs) else {
            return nil
        }

        let candidates: [Track] = results.sections.flatMap(\.items).compactMap {
            if case .song(let t) = $0 { return t }
            return nil
        }
        guard !candidates.isEmpty else { return nil }

        let wantedTitle = spTrack.title.lowercased()
        let wantedArtists = spTrack.artists.map { $0.lowercased() }

        let best = candidates.max { a, b in
            scoreCandidate(a, title: wantedTitle, artists: wantedArtists, durationSec: spTrack.durationSeconds)
            < scoreCandidate(b, title: wantedTitle, artists: wantedArtists, durationSec: spTrack.durationSeconds)
        }

        guard var matched = best else { return nil }
        if matched.thumbnailURL == nil { matched.thumbnailURL = spTrack.artworkURL }
        matchedTrackCache[spTrack.id] = matched
        return matched
    }

    private func scoreCandidate(_ cand: Track, title: String, artists: [String], durationSec: Int) -> Int {
        var score = 0
        let cTitle = cand.title.lowercased()
        let cArtists = cand.artistDisplay.lowercased()
        if cTitle == title { score += 40 }
        else if cTitle.contains(title) || title.contains(cTitle) { score += 22 }
        if artists.contains(where: { !$0.isEmpty && (cArtists.contains($0) || $0.contains(cArtists)) }) {
            score += 30
        }
        if durationSec > 0, let cd = cand.durationSeconds, cd > 0 {
            let diff = abs(cd - durationSec)
            if diff <= 3 { score += 25 }
            else if diff <= 10 { score += 15 }
            else if diff <= 25 { score += 5 }
            else { score -= 12 }
        }
        if cTitle.contains("cover") && !title.contains("cover") { score -= 20 }
        if cTitle.contains("karaoke") && !title.contains("karaoke") { score -= 25 }
        return score
    }

    // MARK: - REST & GraphQL Transports

    private func restGet(path: String) async throws -> [String: Any] {
        guard let token = accessToken, !token.isEmpty else {
            throw SpotifyServiceError.notAuthenticated
        }
        guard let url = URL(string: restBase + path) else { throw SpotifyServiceError.invalidResponse }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")
        if !clientId.isEmpty, let auth = try? await getClientToken(clientId: clientId) {
            req.setValue(auth.token, forHTTPHeaderField: "client-token")
            req.setValue(auth.version, forHTTPHeaderField: "spotify-app-version")
        }

        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw SpotifyServiceError.invalidResponse }
        if http.statusCode == 401 { throw SpotifyServiceError.unauthorized }
        if http.statusCode == 429 { throw SpotifyServiceError.rateLimited }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw SpotifyServiceError.httpError(http.statusCode, msg)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyServiceError.invalidResponse
        }
        return json
    }

    private func graphqlPost(
        operationName: String,
        variables: [String: Any],
        extraHeaders: [String: String] = [:]
    ) async throws -> [String: Any] {
        guard let token = accessToken, !token.isEmpty else {
            throw SpotifyServiceError.notAuthenticated
        }

        var headers = extraHeaders
        if !clientId.isEmpty, let auth = try? await getClientToken(clientId: clientId) {
            headers["client-token"] = auth.token
            headers["spotify-app-version"] = auth.version
        }

        let hash = hashes[operationName] ?? ""
        do {
            return try await executeGraphQL(operationName: operationName, hash: hash, token: token, variables: variables, headers: headers)
        } catch SpotifyServiceError.httpError(_, let msg) where msg.localizedCaseInsensitiveContains("PersistedQueryNotFound") {
            await refreshHashesFromWebPlayer()
            let updatedHash = hashes[operationName] ?? hash
            return try await executeGraphQL(operationName: operationName, hash: updatedHash, token: token, variables: variables, headers: headers)
        }
    }

    private func executeGraphQL(
        operationName: String,
        hash: String,
        token: String,
        variables: [String: Any],
        headers: [String: String]
    ) async throws -> [String: Any] {
        let payload: [String: Any] = [
            "variables": variables,
            "operationName": operationName,
            "extensions": [
                "persistedQuery": [
                    "version": 1,
                    "sha256Hash": hash
                ]
            ]
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: payload)

        for attempt in 0..<3 {
            var req = URLRequest(url: gqlURL, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
            req.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
            req.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
            req.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            req.httpBody = bodyData

            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw SpotifyServiceError.invalidResponse }

            if http.statusCode == 401 { throw SpotifyServiceError.unauthorized }
            if http.statusCode == 429 {
                let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? Double(2 * (attempt + 1))
                if attempt < 2 {
                    try? await Task.sleep(for: .seconds(wait))
                    continue
                }
                throw SpotifyServiceError.rateLimited
            }
            guard (200...299).contains(http.statusCode) else {
                let text = String(data: data, encoding: .utf8) ?? ""
                throw SpotifyServiceError.httpError(http.statusCode, text)
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw SpotifyServiceError.invalidResponse
            }
            if let errors = array(json["errors"]), !errors.isEmpty {
                let msg = (dict(errors.first)?["message"] as? String) ?? "GraphQL Error"
                throw SpotifyServiceError.httpError(400, msg)
            }
            return json
        }
        throw SpotifyServiceError.rateLimited
    }

    private func getClientToken(clientId: String) async throws -> (token: String, version: String) {
        if let cached = cachedClientToken, cached.clientId == clientId, cached.expiresAt > Date().addingTimeInterval(30) {
            return (cached.token, cached.version)
        }

        var pageReq = URLRequest(url: URL(string: "https://open.spotify.com/")!, timeoutInterval: 12)
        pageReq.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")
        let (pageData, pageResp) = try await session.data(for: pageReq)
        let html = String(data: pageData, encoding: .utf8) ?? ""

        var version = "1.3.17.858"
        if let regex = try? NSRegularExpression(pattern: #"<script[^>]*id="appServerConfig"[^>]*>([^<]+)</script>"#),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let range = Range(match.range(at: 1), in: html),
           let b64 = Data(base64Encoded: String(html[range])),
           let cfg = try? JSONSerialization.jsonObject(with: b64) as? [String: Any],
           let v = cfg["clientVersion"] as? String, !v.isEmpty {
            version = v
        }

        var deviceId = UUID().uuidString
        if let http = pageResp as? HTTPURLResponse,
           let setCookie = http.allHeaderFields["Set-Cookie"] as? String,
           let spT = setCookie.components(separatedBy: ";").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("sp_t=") }) {
            deviceId = spT.components(separatedBy: "=").last ?? deviceId
        }

        let payload: [String: Any] = [
            "client_data": [
                "client_version": version,
                "client_id": clientId,
                "js_sdk_data": [
                    "device_brand": "Apple",
                    "device_model": "Mac",
                    "os": "macos",
                    "os_version": "26.0",
                    "device_id": deviceId,
                    "device_type": "computer"
                ]
            ]
        ]

        var tokReq = URLRequest(url: clientTokenURL, timeoutInterval: 12)
        tokReq.httpMethod = "POST"
        tokReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        tokReq.setValue("application/json", forHTTPHeaderField: "Accept")
        tokReq.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")
        tokReq.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (tokData, tokResp) = try await session.data(for: tokReq)
        guard let http = tokResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: tokData) as? [String: Any],
              let granted = dict(json["granted_token"]),
              let tok = granted["token"] as? String, !tok.isEmpty else {
            throw SpotifyServiceError.invalidResponse
        }
        let ttl = (granted["expires_after_seconds"] as? NSNumber)?.doubleValue ?? 3600
        cachedClientToken = (clientId, tok, version, Date().addingTimeInterval(max(60, ttl - 30)))
        return (tok, version)
    }

    private func refreshHashesFromWebPlayer() async {
        guard Date().timeIntervalSince(lastHashRefresh) > 60 else { return }
        lastHashRefresh = Date()

        var pageReq = URLRequest(url: URL(string: "https://open.spotify.com/")!, timeoutInterval: 12)
        pageReq.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (pageData, _) = try? await session.data(for: pageReq),
              let html = String(data: pageData, encoding: .utf8),
              let bundleRegex = try? NSRegularExpression(pattern: #"https://open\.spotifycdn\.com/cdn/build/web-player/web-player\.[a-f0-9]+\.js"#),
              let match = bundleRegex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range, in: html),
              let jsURL = URL(string: String(html[range])) else { return }

        var jsReq = URLRequest(url: jsURL, timeoutInterval: 18)
        jsReq.setValue(webUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (jsData, _) = try? await session.data(for: jsReq),
              let script = String(data: jsData, encoding: .utf8) else { return }

        for op in Array(hashes.keys) {
            let pat = #"["']\#(op)["']\s*,\s*["']query["']\s*,\s*["']([a-f0-9]{64})["']"#
            if let r = try? NSRegularExpression(pattern: pat),
               let m = r.firstMatch(in: script, range: NSRange(script.startIndex..., in: script)),
               let hr = Range(m.range(at: 1), in: script) {
                hashes[op] = String(script[hr])
            }
        }
    }

    // MARK: - JSON Parsing Helpers

    private func parseTrack(_ data: [String: Any], uriOverride: String?) -> SpotifyTrackModel? {
        let uri = uriOverride ?? (data["uri"] as? String) ?? (data["_uri"] as? String) ?? ""
        let id = uri.components(separatedBy: ":").last ?? UUID().uuidString
        guard let name = data["name"] as? String, !name.isEmpty else { return nil }

        let artists: [String] = (array(dict(data["artists"])?["items"]) ?? []).compactMap {
            dict(dict($0)?["profile"])?["name"] as? String
        }
        let albumObj = dict(data["albumOfTrack"])
        let albumName = albumObj?["name"] as? String
        let art = bestImage(dict(albumObj?["coverArt"])?["sources"])

        var durationMs = (dict(data["duration"])?["totalMilliseconds"] as? Int)
            ?? (data["durationMs"] as? Int)
            ?? (data["duration_ms"] as? Int)
            ?? 0
        if durationMs == 0, let sec = data["duration"] as? Int { durationMs = sec * 1000 }

        return SpotifyTrackModel(
            id: id,
            title: name,
            artists: artists,
            albumName: albumName,
            durationSeconds: durationMs / 1000,
            artworkURL: art
        )
    }

    private func parseRESTTrack(_ obj: [String: Any]) -> SpotifyTrackModel? {
        guard let id = obj["id"] as? String, !id.isEmpty,
              let name = obj["name"] as? String, !name.isEmpty else { return nil }
        let artists = (array(obj["artists"]) ?? []).compactMap { dict($0)?["name"] as? String }
        let albumObj = dict(obj["album"])
        let albumName = albumObj?["name"] as? String
        let art = bestImage(albumObj?["images"])
        let durMs = (obj["duration_ms"] as? Int) ?? 0
        return SpotifyTrackModel(
            id: id,
            title: name,
            artists: artists,
            albumName: albumName,
            durationSeconds: durMs / 1000,
            artworkURL: art
        )
    }

    private func bestImage(_ sources: Any?) -> String? {
        guard let arr = array(sources) else { return nil }
        let pairs = arr.compactMap { entry -> (String, Int)? in
            guard let d = dict(entry), let u = d["url"] as? String, !u.isEmpty else { return nil }
            return (u, (d["width"] as? Int) ?? 0)
        }
        return pairs.max(by: { $0.1 < $1.1 })?.0 ?? pairs.first?.0
    }

    private func dict(_ v: Any?) -> [String: Any]? { v as? [String: Any] }
    private func array(_ v: Any?) -> [Any]? { v as? [Any] }
}

// MARK: - Background WKWebView Token Harvester (Hosted in Hidden Window so WebKit Never Throttles JS)

@MainActor
public final class SpotifyTokenHarvester: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    public static let tokenHookJS = """
    (function() {
      if (location.origin !== 'https://open.spotify.com' || window.__convxSpotifyHook) return;
      window.__convxSpotifyHook = true;
      function report(body) {
        try { window.webkit.messageHandlers.convxSpotifyToken.postMessage(String(body)); } catch (_) {}
      }
      function isToken(url) {
        try {
          var u = new URL(String(url), location.href);
          return u.origin === 'https://open.spotify.com' && (u.pathname === '/api/token' || u.pathname === '/get_access_token');
        } catch (_) { return false; }
      }
      var origFetch = window.fetch;
      window.fetch = function(input) {
        var res = origFetch.apply(this, arguments);
        if (isToken(input && input.url ? input.url : input)) {
          res.then(function(r) { r.clone().text().then(report).catch(function(){}); }).catch(function(){});
        }
        return res;
      };
      var origOpen = XMLHttpRequest.prototype.open;
      var origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(m, url) { this.__convxTokenUrl = url; return origOpen.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function() {
        var xhr = this;
        xhr.addEventListener('load', function() { if (isToken(xhr.__convxTokenUrl)) { try { report(xhr.responseText); } catch(_){} } });
        return origSend.apply(this, arguments);
      };
      function checkSessionEl() {
        try { var el = document.getElementById('session'); if (el && el.textContent) report(el.textContent); } catch (_) {}
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', checkSessionEl);
      } else {
        checkSessionEl();
      }
    })();
    """

    private var offscreenWindow: NSWindow?
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<SpotifyInternalToken, Error>?
    private var timeoutTask: Task<Void, Never>?

    public static func parseTokenPayload(_ payload: String) -> SpotifyInternalToken? {
        guard let data = payload.data(using: .utf8),
              let token = try? JSONDecoder().decode(SpotifyInternalToken.self, from: data) else {
            return nil
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        guard !token.isAnonymous, !token.accessToken.isEmpty, token.accessTokenExpirationTimestampMs > nowMs else {
            return nil
        }
        return token
    }

    public func harvestToken(spDc: String, spKey: String?) async throws -> SpotifyInternalToken {
        return try await withCheckedThrowingContinuation { cont in
            self.continuation = cont

            let config = WKWebViewConfiguration()
            config.websiteDataStore = SpotifyWebStore.dataStore
            let uc = WKUserContentController()
            uc.add(self, name: "convxSpotifyToken")
            uc.addUserScript(WKUserScript(source: Self.tokenHookJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            config.userContentController = uc

            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 720), configuration: config)
            wv.navigationDelegate = self
            wv.customUserAgent = SpotifyWebStore.safariUserAgent
            self.webView = wv

            // Host inside a tiny transparent offscreen window so macOS WebKit boots the full JS engine unthrottled
            let win = NSWindow(
                contentRect: NSRect(x: -4000, y: -4000, width: 1024, height: 720),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.alphaValue = 0.0
            win.isReleasedWhenClosed = false
            win.contentView = wv
            win.orderBack(nil)
            self.offscreenWindow = win

            let cookieStore = config.websiteDataStore.httpCookieStore
            let group = DispatchGroup()

            if let dcCookie = HTTPCookie(properties: [
                .domain: ".spotify.com",
                .path: "/",
                .name: "sp_dc",
                .value: spDc,
                .secure: "TRUE"
            ]) {
                group.enter()
                cookieStore.setCookie(dcCookie) { group.leave() }
            }
            if let spKey, !spKey.isEmpty, let keyCookie = HTTPCookie(properties: [
                .domain: ".spotify.com",
                .path: "/",
                .name: "sp_key",
                .value: spKey,
                .secure: "TRUE"
            ]) {
                group.enter()
                cookieStore.setCookie(keyCookie) { group.leave() }
            }

            group.notify(queue: .main) { [weak self] in
                guard let self else { return }
                self.webView?.load(URLRequest(url: URL(string: "https://open.spotify.com/")!))
            }

            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(28))
                guard !Task.isCancelled else { return }
                self?.finish(with: .failure(SpotifyServiceError.tokenHarvestTimeout))
            }
        }
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? String,
              let token = Self.parseTokenPayload(body) else { return }
        finish(with: .success(token))
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.evaluateJavaScript(Self.tokenHookJS, completionHandler: nil)
    }

    private func finish(with result: Result<SpotifyInternalToken, Error>) {
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "convxSpotifyToken")
        webView = nil
        offscreenWindow?.orderOut(nil)
        offscreenWindow = nil
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume(with: result)
    }
}
