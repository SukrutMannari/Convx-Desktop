import Foundation

// MARK: - InnerTube YouTube Music Client (Ad-Free, Ported from Convx)

public enum InnerTubeError: LocalizedError {
    case httpError(Int)
    case invalidJSON
    case unplayable(String)
    case streamNotFound

    public var errorDescription: String? {
        switch self {
        case .httpError(let code): return "YouTube Music returned HTTP \(code)."
        case .invalidJSON: return "Could not decode YouTube Music response."
        case .unplayable(let reason): return reason
        case .streamNotFound: return "No playable audio stream was found for this track."
        }
    }
}

public actor InnerTubeClient {
    public static let shared = InnerTubeClient()

    private let session: URLSession
    private var cookie: String?
    private var visitorData: String?
    private var dataSyncId: String?
    private var countryCode: String = "US"
    private var languageCode: String = "en"
    private var streamCache: [String: ResolvedAudioStream] = [:]

    public init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 35
        config.httpMaximumConnectionsPerHost = 12
        self.session = URLSession(configuration: config)
    }

    public func configureSession(cookie: String?, visitorData: String?, dataSyncId: String?, countryCode: String = "US") {
        if let raw = cookie, !raw.isEmpty {
            let cleaned = YouTubeAuthSigner.sanitizeCookieString(raw)
            self.cookie = cleaned.isEmpty ? nil : cleaned
        } else {
            self.cookie = nil
        }
        self.visitorData = visitorData?.isEmpty == true ? nil : visitorData
        self.dataSyncId = dataSyncId?.isEmpty == true ? nil : dataSyncId
        self.countryCode = countryCode.isEmpty ? "US" : countryCode
        self.streamCache.removeAll()
    }

    public var isSignedIn: Bool {
        guard let cookie else { return false }
        return YouTubeAuthSigner.hasAccountSession(cookie)
    }

    // MARK: - Raw POST Helper

    private func post(
        endpoint: String,
        client: InnerTubeClientProfile,
        body: [String: Any],
        continuation: String? = nil,
        sendAuth: Bool = true,
        timeout: TimeInterval = 18
    ) async throws -> [String: Any] {
        var comps = URLComponents(string: "https://\(client.host)/youtubei/v1/\(endpoint)")!
        var queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        if let continuation, !continuation.isEmpty {
            queryItems.append(URLQueryItem(name: "continuation", value: continuation))
            queryItems.append(URLQueryItem(name: "ctoken", value: continuation))
        }
        comps.queryItems = queryItems

        var request = URLRequest(url: comps.url!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue(client.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://\(client.host)", forHTTPHeaderField: "X-Origin")
        request.setValue("https://\(client.host)/", forHTTPHeaderField: "Referer")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        if let visitorData, !visitorData.isEmpty {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        if sendAuth && client.loginSupported, let cookie, !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
            if let auth = YouTubeAuthSigner.authorizationHeader(cookieString: cookie, origin: "https://\(client.host)") {
                request.setValue(auth, forHTTPHeaderField: "Authorization")
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            // If an authenticated request fails with 401 (e.g. expired session), gracefully retry unauthenticated
            if http.statusCode == 401 && sendAuth && cookie != nil {
                var guestBody = body
                if var ctx = guestBody["context"] as? [String: Any] {
                    ctx.removeValue(forKey: "user")
                    guestBody["context"] = ctx
                }
                return try await post(
                    endpoint: endpoint,
                    client: client,
                    body: guestBody,
                    continuation: continuation,
                    sendAuth: false,
                    timeout: timeout
                )
            }
            throw InnerTubeError.httpError(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidJSON
        }
        // Capture visitorData automatically when returned
        if self.visitorData == nil,
           let ctx = InnerTubeParser.dict(json["responseContext"]),
           let vd = InnerTubeParser.string(ctx["visitorData"]), !vd.isEmpty {
            self.visitorData = vd
        }
        return json
    }

    private func browseRaw(browseId: String? = nil, params: String? = nil, continuation: String? = nil) async throws -> [String: Any] {
        var body: [String: Any] = [
            "context": InnerTubeClientProfile.webRemix.contextDictionary(
                gl: countryCode, hl: languageCode, visitorData: visitorData, dataSyncId: dataSyncId
            )
        ]
        if let browseId { body["browseId"] = browseId }
        if let params { body["params"] = params }
        return try await post(endpoint: "browse", client: .webRemix, body: body, continuation: continuation)
    }

    // MARK: - Home Feed

    public func fetchHome(params: String? = nil, continuation: String? = nil) async throws -> HomeFeed {
        let json = try await browseRaw(
            browseId: continuation == nil ? "FEmusic_home" : nil,
            params: params,
            continuation: continuation
        )

        if continuation != nil {
            let slc = InnerTubeParser.dict(InnerTubeParser.dict(json["continuationContents"])?["sectionListContinuation"])
            let nextCont = InnerTubeParser.continuationToken(from: slc?["continuations"])
            var sections: [HomeSection] = []
            for entry in InnerTubeParser.array(slc?["contents"]) ?? [] {
                if let d = InnerTubeParser.dict(entry), let sec = InnerTubeParser.parseSection(d).section {
                    sections.append(sec)
                }
            }
            return HomeFeed(chips: [], sections: sections, continuation: nextCont)
        }

        let tabs = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"]) ?? []
        let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])

        let chipRenderers = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(slr?["header"])?["chipCloudRenderer"])?["chips"]) ?? []
        let chips: [HomeChip] = chipRenderers.compactMap { entry in
            guard let chip = InnerTubeParser.dict(InnerTubeParser.dict(entry)?["chipCloudChipRenderer"]),
                  let title = InnerTubeParser.runsText(chip["text"]) else { return nil }
            let be = InnerTubeParser.dict(InnerTubeParser.dict(chip["navigationEndpoint"])?["browseEndpoint"])
            return HomeChip(
                title: title,
                browseId: InnerTubeParser.string(be?["browseId"]),
                params: InnerTubeParser.string(be?["params"]),
                isSelected: (chip["isSelected"] as? Bool) ?? false
            )
        }

        var sections: [HomeSection] = []
        for entry in InnerTubeParser.array(slr?["contents"]) ?? [] {
            if let d = InnerTubeParser.dict(entry), let sec = InnerTubeParser.parseSection(d).section {
                sections.append(sec)
            }
        }
        let nextCont = InnerTubeParser.continuationToken(from: slr?["continuations"])
        return HomeFeed(chips: chips, sections: sections, continuation: nextCont)
    }

    // MARK: - Explore / New & Moods

    public func fetchExplore() async throws -> ExploreFeed {
        let json = try await browseRaw(browseId: "FEmusic_explore")
        let tabs = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"]) ?? []
        let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])

        var sections: [HomeSection] = []
        var moods: [MoodCategory] = []
        for entry in InnerTubeParser.array(slr?["contents"]) ?? [] {
            guard let d = InnerTubeParser.dict(entry) else { continue }
            let parsed = InnerTubeParser.parseSection(d)
            if let sec = parsed.section { sections.append(sec) }
            if !parsed.moods.isEmpty { moods.append(contentsOf: parsed.moods) }
        }
        return ExploreFeed(sections: sections, moodsAndGenres: moods)
    }

    // MARK: - Charts

    public func fetchCharts() async throws -> [HomeSection] {
        let json = try await browseRaw(browseId: "FEmusic_charts")
        let tabs = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"]) ?? []
        let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])
        var sections: [HomeSection] = []
        for entry in InnerTubeParser.array(slr?["contents"]) ?? [] {
            if let d = InnerTubeParser.dict(entry), let sec = InnerTubeParser.parseSection(d).section {
                sections.append(sec)
            }
        }
        return sections
    }

    // MARK: - Generic Browse (Moods, See All, Genre Pages)

    public func fetchBrowse(browseId: String, params: String? = nil) async throws -> (title: String, sections: [HomeSection]) {
        let json = try await browseRaw(browseId: browseId, params: params)
        let title = InnerTubeParser.runsText(InnerTubeParser.dict(InnerTubeParser.dict(json["header"])?["musicHeaderRenderer"])?["title"]) ?? "Browse"
        let tabs = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"]) ?? []
        let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])
        var sections: [HomeSection] = []
        for entry in InnerTubeParser.array(slr?["contents"]) ?? [] {
            if let d = InnerTubeParser.dict(entry), let sec = InnerTubeParser.parseSection(d).section {
                sections.append(sec)
            }
        }
        return (title, sections)
    }

    // MARK: - Search & Suggestions

    public func searchSuggestions(query: String) async throws -> [String] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        let body: [String: Any] = [
            "context": InnerTubeClientProfile.webRemix.contextDictionary(
                gl: countryCode, hl: languageCode, visitorData: visitorData, dataSyncId: dataSyncId
            ),
            "input": query
        ]
        let json = try await post(endpoint: "music/get_search_suggestions", client: .webRemix, body: body, timeout: 6)
        let contents = InnerTubeParser.array(json["contents"]) ?? []
        var results: [String] = []
        for section in contents {
            let items = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(section)?["searchSuggestionsSectionRenderer"])?["contents"]) ?? []
            for item in items {
                if let sug = InnerTubeParser.dict(InnerTubeParser.dict(item)?["searchSuggestionRenderer"]),
                   let text = InnerTubeParser.runsText(sug["suggestion"]) {
                    results.append(text)
                }
            }
        }
        return results
    }

    public func search(query: String, scope: SearchScopeFilter = .all) async throws -> SearchResultsBundle {
        var body: [String: Any] = [
            "context": InnerTubeClientProfile.webRemix.contextDictionary(
                gl: countryCode, hl: languageCode, visitorData: visitorData, dataSyncId: dataSyncId
            ),
            "query": query
        ]
        if let params = scope.innerTubeParams {
            body["params"] = params
        }
        let json = try await post(endpoint: "search", client: .webRemix, body: body)
        let tabs = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["tabbedSearchResultsRenderer"])?["tabs"]) ?? []
        let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])
        let rawContents = InnerTubeParser.array(slr?["contents"]) ?? []

        var topResult: BrowseCardItem?
        var topSubItems: [BrowseCardItem] = []
        var sections: [HomeSection] = []
        var looseItems: [BrowseCardItem] = []

        for entry in rawContents {
            guard let d = InnerTubeParser.dict(entry) else { continue }
            if let cardShelf = InnerTubeParser.dict(d["musicCardShelfRenderer"]) {
                let parsed = InnerTubeParser.parseCardShelf(cardShelf)
                topResult = parsed.top
                topSubItems = parsed.subItems
            } else if let itemSec = InnerTubeParser.dict(d["itemSectionRenderer"]) {
                for sub in InnerTubeParser.array(itemSec["contents"]) ?? [] {
                    guard let sd = InnerTubeParser.dict(sub) else { continue }
                    if let resp = InnerTubeParser.dict(sd["musicResponsiveListItemRenderer"]),
                       let item = InnerTubeParser.parseResponsiveListItem(resp) {
                        looseItems.append(item)
                    } else if let sec = InnerTubeParser.parseSection(sd).section {
                        sections.append(sec)
                    }
                }
            } else if let sec = InnerTubeParser.parseSection(d).section {
                sections.append(sec)
            }
        }

        if !looseItems.isEmpty {
            // Group loose unfiltered results cleanly by type (just like Apple Music Search)
            let songs = looseItems.filter { if case .song = $0 { return true }; return false }
            let albums = looseItems.filter { if case .album = $0 { return true }; return false }
            let artists = looseItems.filter { if case .artist = $0 { return true }; return false }
            let playlists = looseItems.filter { if case .playlist = $0 { return true }; return false }
            if !songs.isEmpty { sections.append(HomeSection(title: "Songs", items: songs, isQuickPicks: true)) }
            if !artists.isEmpty { sections.append(HomeSection(title: "Artists", items: artists)) }
            if !albums.isEmpty { sections.append(HomeSection(title: "Albums", items: albums)) }
            if !playlists.isEmpty { sections.append(HomeSection(title: "Playlists", items: playlists)) }
        }

        return SearchResultsBundle(topResult: topResult, topSubItems: topSubItems, sections: sections)
    }

    // MARK: - Album Detail

    public func fetchAlbum(browseId: String) async throws -> AlbumDetail {
        let json = try await browseRaw(browseId: browseId)
        let twoCol = InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["twoColumnBrowseResultsRenderer"])

        // Header lives either in twoCol.tabs[0] or top-level header
        var header: [String: Any]?
        if let tabs = InnerTubeParser.array(twoCol?["tabs"]),
           let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"]),
           let firstContent = InnerTubeParser.dict(InnerTubeParser.array(slr["contents"])?.first) {
            header = InnerTubeParser.dict(firstContent["musicResponsiveHeaderRenderer"])
                ?? InnerTubeParser.dict(firstContent["musicDetailHeaderRenderer"])
        }
        if header == nil {
            header = InnerTubeParser.dict(InnerTubeParser.dict(json["header"])?["musicDetailHeaderRenderer"])
                ?? InnerTubeParser.dict(InnerTubeParser.dict(json["header"])?["musicResponsiveHeaderRenderer"])
        }

        let title = InnerTubeParser.runsText(header?["title"]) ?? "Album"
        let thumb = InnerTubeParser.bestThumbnail(header?["thumbnail"])
        let straplineRuns = InnerTubeParser.runsList(header?["straplineTextOne"])
        let subtitleRuns = InnerTubeParser.runsList(header?["subtitle"])
        let subtitleText = InnerTubeParser.runsText(header?["subtitle"]) ?? ""
        let secondSubtitle = InnerTubeParser.runsText(header?["secondSubtitle"]) ?? ""
        let fullSubtitle = [subtitleText, secondSubtitle].filter { !$0.isEmpty }.joined(separator: " • ")
        let desc = InnerTubeParser.runsText(InnerTubeParser.dict(InnerTubeParser.dict(header?["description"])?["musicDescriptionShelfRenderer"])?["description"])

        var albumArtists: [ArtistRef] = []
        for r in straplineRuns + subtitleRuns {
            if let text = InnerTubeParser.string(r["text"]),
               let be = InnerTubeParser.dict(InnerTubeParser.dict(r["navigationEndpoint"])?["browseEndpoint"]),
               let bid = InnerTubeParser.string(be["browseId"]), bid.hasPrefix("UC") {
                if !albumArtists.contains(where: { $0.name == text }) {
                    albumArtists.append(ArtistRef(name: text, browseId: bid))
                }
            }
        }
        if albumArtists.isEmpty, let strap = InnerTubeParser.runsText(header?["straplineTextOne"]) {
            albumArtists = [ArtistRef(name: strap)]
        }

        let year = (subtitleRuns.compactMap { InnerTubeParser.string($0["text"]) }).first(where: { $0.count == 4 && Int($0) != nil })
        let albumRef = AlbumRef(name: title, browseId: browseId)
        let albumItem = AlbumItem(
            browseId: browseId,
            playlistId: nil,
            title: title,
            artists: albumArtists,
            year: year,
            thumbnailURL: thumb,
            isExplicit: false
        )

        // Tracks & related shelves
        let secondarySlr = InnerTubeParser.dict(InnerTubeParser.dict(twoCol?["secondaryContents"])?["sectionListRenderer"])
            ?? InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"])?.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])

        var tracks: [Track] = []
        var otherVersions: [AlbumItem] = []
        var relatedSections: [HomeSection] = []

        for entry in InnerTubeParser.array(secondarySlr?["contents"]) ?? [] {
            guard let d = InnerTubeParser.dict(entry) else { continue }
            if let shelf = InnerTubeParser.dict(d["musicShelfRenderer"]) {
                for row in InnerTubeParser.array(shelf["contents"]) ?? [] {
                    if let resp = InnerTubeParser.dict(InnerTubeParser.dict(row)?["musicResponsiveListItemRenderer"]),
                       case .song(let track) = InnerTubeParser.parseResponsiveListItem(resp, defaultAlbum: albumRef, defaultArtists: albumArtists, defaultThumb: thumb) {
                        tracks.append(track)
                    }
                }
            } else if let sec = InnerTubeParser.parseSection(d).section {
                if sec.title.lowercased().contains("other version") {
                    for it in sec.items {
                        if case .album(let a) = it { otherVersions.append(a) }
                    }
                } else {
                    relatedSections.append(sec)
                }
            }
        }

        return AlbumDetail(
            album: albumItem,
            subtitle: fullSubtitle,
            description: desc,
            tracks: tracks,
            otherVersions: otherVersions,
            relatedSections: relatedSections
        )
    }

    // MARK: - Playlist Detail

    public func fetchPlaylist(browseId: String) async throws -> PlaylistDetail {
        let normalizedBrowseId = browseId.hasPrefix("VL") || browseId.hasPrefix("FE") ? browseId : "VL\(browseId)"
        let json = try await browseRaw(browseId: normalizedBrowseId)
        let twoCol = InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["twoColumnBrowseResultsRenderer"])

        var header: [String: Any]?
        if let tabs = InnerTubeParser.array(twoCol?["tabs"]),
           let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"]),
           let firstContent = InnerTubeParser.dict(InnerTubeParser.array(slr["contents"])?.first) {
            header = InnerTubeParser.dict(firstContent["musicResponsiveHeaderRenderer"])
                ?? InnerTubeParser.dict(firstContent["musicEditablePlaylistDetailHeaderRenderer"])?["header"].flatMap { InnerTubeParser.dict(InnerTubeParser.dict($0)?["musicResponsiveHeaderRenderer"]) }
        }
        if header == nil {
            header = InnerTubeParser.dict(InnerTubeParser.dict(json["header"])?["musicDetailHeaderRenderer"])
                ?? InnerTubeParser.dict(InnerTubeParser.dict(json["header"])?["musicResponsiveHeaderRenderer"])
        }

        let title = InnerTubeParser.runsText(header?["title"]) ?? "Playlist"
        let thumb = InnerTubeParser.bestThumbnail(header?["thumbnail"])
        let author = InnerTubeParser.runsText(header?["straplineTextOne"]) ?? InnerTubeParser.runsText(header?["subtitle"])
        let secondSub = InnerTubeParser.runsText(header?["secondSubtitle"]) ?? ""
        let subtitle = [author, secondSub].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ")
        let desc = InnerTubeParser.runsText(InnerTubeParser.dict(InnerTubeParser.dict(header?["description"])?["musicDescriptionShelfRenderer"])?["description"])

        let secondarySlr = InnerTubeParser.dict(InnerTubeParser.dict(twoCol?["secondaryContents"])?["sectionListRenderer"])
            ?? InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"])?.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])

        var tracks: [Track] = []
        var continuation: String?

        for entry in InnerTubeParser.array(secondarySlr?["contents"]) ?? [] {
            guard let d = InnerTubeParser.dict(entry) else { continue }
            let shelf = InnerTubeParser.dict(d["musicPlaylistShelfRenderer"]) ?? InnerTubeParser.dict(d["musicShelfRenderer"])
            if let shelf {
                for row in InnerTubeParser.array(shelf["contents"]) ?? [] {
                    guard let rowDict = InnerTubeParser.dict(row) else { continue }
                    if let resp = InnerTubeParser.dict(rowDict["musicResponsiveListItemRenderer"]),
                       case .song(let track) = InnerTubeParser.parseResponsiveListItem(resp) {
                        tracks.append(track)
                    } else if let contRenderer = InnerTubeParser.dict(rowDict["continuationItemRenderer"]),
                              let tok = InnerTubeParser.string(InnerTubeParser.dict(InnerTubeParser.dict(contRenderer["continuationEndpoint"])?["continuationCommand"])?["token"]) {
                        continuation = tok
                    }
                }
                if continuation == nil {
                    continuation = InnerTubeParser.continuationToken(from: shelf["continuations"])
                }
            }
        }

        let pid = normalizedBrowseId.hasPrefix("VL") ? String(normalizedBrowseId.dropFirst(2)) : normalizedBrowseId
        let item = PlaylistItem(
            browseId: normalizedBrowseId,
            playlistId: pid,
            title: title,
            author: author,
            songCountText: secondSub.isEmpty ? "\(tracks.count) songs" : secondSub,
            thumbnailURL: thumb ?? tracks.first?.thumbnailURL,
            isLocal: false
        )
        return PlaylistDetail(playlist: item, subtitle: subtitle, description: desc, tracks: tracks, continuation: continuation)
    }

    // MARK: - Artist Detail

    public func fetchArtist(browseId: String) async throws -> ArtistDetail {
        let json = try await browseRaw(browseId: browseId)
        let hdrRoot = InnerTubeParser.dict(json["header"])
        let hdr = InnerTubeParser.dict(hdrRoot?["musicImmersiveHeaderRenderer"])
            ?? InnerTubeParser.dict(hdrRoot?["musicVisualHeaderRenderer"])
            ?? InnerTubeParser.dict(hdrRoot?["musicHeaderRenderer"])

        let name = InnerTubeParser.runsText(hdr?["title"]) ?? "Artist"
        let desc = InnerTubeParser.runsText(hdr?["description"])
        let thumb = InnerTubeParser.bestThumbnail(hdr?["thumbnail"])
        let subs = InnerTubeParser.runsText(InnerTubeParser.dict(InnerTubeParser.dict(hdr?["subscriptionButton"])?["subscribeButtonRenderer"])?["subscriberCountText"])
            ?? InnerTubeParser.runsText(InnerTubeParser.dict(InnerTubeParser.dict(hdr?["subscriptionButton"])?["subscribeButtonRenderer"])?["longSubscriberCountText"])

        let shuffleId = InnerTubeParser.string(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(hdr?["playButton"])?["buttonRenderer"])?["navigationEndpoint"])?["watchEndpoint"].flatMap { InnerTubeParser.dict($0)?["playlistId"] })
        let radioId = InnerTubeParser.string(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(hdr?["startRadioButton"])?["buttonRenderer"])?["navigationEndpoint"])?["watchEndpoint"].flatMap { InnerTubeParser.dict($0)?["playlistId"] })

        let tabs = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"]) ?? []
        let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])

        var topSongs: [Track] = []
        var sections: [HomeSection] = []
        var aboutText = desc

        for entry in InnerTubeParser.array(slr?["contents"]) ?? [] {
            guard let d = InnerTubeParser.dict(entry) else { continue }
            if let shelf = InnerTubeParser.dict(d["musicShelfRenderer"]) {
                let songs: [Track] = (InnerTubeParser.array(shelf["contents"]) ?? []).compactMap { row in
                    guard let resp = InnerTubeParser.dict(InnerTubeParser.dict(row)?["musicResponsiveListItemRenderer"]),
                          case .song(let t) = InnerTubeParser.parseResponsiveListItem(resp, defaultArtists: [ArtistRef(name: name, browseId: browseId)]) else { return nil }
                    return t
                }
                if topSongs.isEmpty { topSongs = songs }
            } else if let descShelf = InnerTubeParser.dict(d["musicDescriptionShelfRenderer"]) {
                if aboutText == nil {
                    aboutText = InnerTubeParser.runsText(descShelf["description"])
                }
            } else if let sec = InnerTubeParser.parseSection(d).section {
                sections.append(sec)
            }
        }

        let artistItem = ArtistItem(
            browseId: browseId,
            name: name,
            subtitle: subs,
            thumbnailURL: thumb,
            shuffleEndpointId: shuffleId,
            radioEndpointId: radioId
        )

        return ArtistDetail(
            artist: artistItem,
            bannerURL: thumb.flatMap { URL(string: ArtworkURLHelper.highRes($0, size: 1200)) },
            description: aboutText,
            subscriberCount: subs,
            topSongs: topSongs,
            sections: sections
        )
    }

    // MARK: - Watch Next (Autoplay Radio Queue & Native Lyrics BrowseId)

    public func fetchWatchNext(videoId: String, playlistId: String? = nil) async throws -> (tracks: [Track], lyricsBrowseId: String?, relatedBrowseId: String?) {
        var body: [String: Any] = [
            "context": InnerTubeClientProfile.webRemix.contextDictionary(
                gl: countryCode, hl: languageCode, visitorData: visitorData, dataSyncId: dataSyncId
            ),
            "videoId": videoId,
            "isAudioOnly": true,
            "enablePersistentPlaylistPanel": true
        ]
        if let playlistId, !playlistId.isEmpty {
            body["playlistId"] = playlistId
        } else {
            body["playlistId"] = "RDAMVM\(videoId)"
        }
        let json = try await post(endpoint: "next", client: .webRemix, body: body, timeout: 12)
        let tabs = InnerTubeParser.array(
            InnerTubeParser.dict(
                InnerTubeParser.dict(
                    InnerTubeParser.dict(
                        InnerTubeParser.dict(json["contents"])?["singleColumnMusicWatchNextResultsRenderer"]
                    )?["tabbedRenderer"]
                )?["watchNextTabbedResultsRenderer"]
            )?["tabs"]
        ) ?? []

        var tracks: [Track] = []
        var lyricsBrowseId: String?
        var relatedBrowseId: String?

        for tabEntry in tabs {
            guard let tab = InnerTubeParser.dict(InnerTubeParser.dict(tabEntry)?["tabRenderer"]) else { continue }
            let tabTitle = (InnerTubeParser.string(tab["title"]) ?? "").lowercased()
            if let bid = InnerTubeParser.string(InnerTubeParser.dict(InnerTubeParser.dict(tab["endpoint"])?["browseEndpoint"])?["browseId"]) {
                if bid.hasPrefix("MPLYt_") || tabTitle.contains("lyric") {
                    lyricsBrowseId = bid
                } else if bid.hasPrefix("MPTRt_") || tabTitle.contains("related") {
                    relatedBrowseId = bid
                }
            }
            if let queueRenderer = InnerTubeParser.dict(InnerTubeParser.dict(tab["content"])?["musicQueueRenderer"]),
               let panel = InnerTubeParser.dict(InnerTubeParser.dict(queueRenderer["content"])?["playlistPanelRenderer"]) {
                for item in InnerTubeParser.array(panel["contents"]) ?? [] {
                    guard let d = InnerTubeParser.dict(item) else { continue }
                    if let videoRenderer = InnerTubeParser.dict(d["playlistPanelVideoRenderer"]),
                       let track = InnerTubeParser.parsePlaylistPanelVideo(videoRenderer) {
                        tracks.append(track)
                    } else if let wrapper = InnerTubeParser.dict(d["playlistPanelVideoWrapperRenderer"]),
                              let primary = InnerTubeParser.dict(InnerTubeParser.dict(wrapper["primaryRenderer"])?["playlistPanelVideoRenderer"]),
                              let track = InnerTubeParser.parsePlaylistPanelVideo(primary) {
                        tracks.append(track)
                    }
                }
            }
        }
        return (tracks, lyricsBrowseId, relatedBrowseId)
    }

    public func fetchYouTubeLyrics(videoId: String) async -> String? {
        guard let next = try? await fetchWatchNext(videoId: videoId),
              let lyricsBrowseId = next.lyricsBrowseId,
              let json = try? await browseRaw(browseId: lyricsBrowseId) else { return nil }
        let tabs = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"]) ?? []
        let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])
        for entry in InnerTubeParser.array(slr?["contents"]) ?? [] {
            if let descShelf = InnerTubeParser.dict(InnerTubeParser.dict(entry)?["musicDescriptionShelfRenderer"]),
               let text = InnerTubeParser.runsText(descShelf["description"]), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    // MARK: - Authenticated YouTube Music Account & Library Sync

    public func fetchAccountProfile() async throws -> (name: String, handle: String?, avatarURL: String?) {
        let body: [String: Any] = [
            "context": InnerTubeClientProfile.webRemix.contextDictionary(
                gl: countryCode, hl: languageCode, visitorData: visitorData, dataSyncId: dataSyncId
            )
        ]
        let json = try await post(endpoint: "account/account_menu", client: .webRemix, body: body, sendAuth: true)
        let actions = InnerTubeParser.array(json["actions"]) ?? []
        for act in actions {
            if let popup = InnerTubeParser.dict(InnerTubeParser.dict(act)?["openPopupAction"]),
               let menu = InnerTubeParser.dict(InnerTubeParser.dict(popup["popup"])?["multiPageMenuRenderer"]),
               let hdr = InnerTubeParser.dict(InnerTubeParser.dict(menu["header"])?["activeAccountHeaderRenderer"]) {
                let name = InnerTubeParser.runsText(hdr["accountName"]) ?? "YouTube Music User"
                let handle = InnerTubeParser.runsText(hdr["channelHandle"]) ?? InnerTubeParser.runsText(hdr["email"])
                let avatar = InnerTubeParser.bestThumbnail(hdr["accountPhoto"])
                return (name, handle, avatar)
            }
        }
        return ("YouTube Music User", nil, nil)
    }

    public func fetchLibraryPlaylists() async throws -> [PlaylistItem] {
        guard isSignedIn else { return [] }
        let json = try await browseRaw(browseId: "FEmusic_liked_playlists")
        let tabs = InnerTubeParser.array(InnerTubeParser.dict(InnerTubeParser.dict(json["contents"])?["singleColumnBrowseResultsRenderer"])?["tabs"]) ?? []
        let slr = InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(InnerTubeParser.dict(tabs.first)?["tabRenderer"])?["content"])?["sectionListRenderer"])
        var playlists: [PlaylistItem] = []
        for entry in InnerTubeParser.array(slr?["contents"]) ?? [] {
            guard let d = InnerTubeParser.dict(entry) else { continue }
            if let sec = InnerTubeParser.parseSection(d).section {
                for item in sec.items {
                    if case .playlist(let p) = item { playlists.append(p) }
                }
            }
        }
        return playlists
    }

    public func fetchLikedSongs() async throws -> [Track] {
        guard isSignedIn else { return [] }
        let detail = try await fetchPlaylist(browseId: "VLLM")
        return detail.tracks
    }

    public func likeTrack(videoId: String, like: Bool) async {
        guard isSignedIn else { return }
        let endpoint = like ? "like/like" : "like/removelike"
        let body: [String: Any] = [
            "context": InnerTubeClientProfile.webRemix.contextDictionary(
                gl: countryCode, hl: languageCode, visitorData: visitorData, dataSyncId: dataSyncId
            ),
            "target": ["videoId": videoId]
        ]
        _ = try? await post(endpoint: endpoint, client: .webRemix, body: body, sendAuth: true)
    }

    // MARK: - Ad-Free Audio Stream Resolution (Convx Multi-Client Chain, Probed Past 1.5MB Window)

    private func ensureVisitorData() async {
        if let v = visitorData, !v.isEmpty { return }
        let body: [String: Any] = [
            "context": InnerTubeClientProfile.webRemix.contextDictionary(
                gl: countryCode, hl: languageCode, visitorData: nil, dataSyncId: nil
            )
        ]
        if let json = try? await post(endpoint: "visitor_id", client: .webRemix, body: body, sendAuth: false, timeout: 6),
           let vd = InnerTubeParser.string(InnerTubeParser.dict(json["responseContext"])?["visitorData"]),
           !vd.isEmpty {
            self.visitorData = vd
        }
    }

    public func resolveAudioStream(videoId: String, quality: AudioQualityPreference = .auto) async throws -> ResolvedAudioStream {
        // Return valid non-expired cached stream immediately
        if let cached = streamCache[videoId], cached.expiresAt.timeIntervalSinceNow > 120 {
            return cached
        }

        await ensureVisitorData()
        var lastError: Error = InnerTubeError.streamNotFound

        for client in InnerTubeClientProfile.streamChain {
            do {
                let body: [String: Any] = [
                    "context": client.contextDictionary(
                        gl: countryCode,
                        hl: languageCode,
                        visitorData: visitorData,
                        dataSyncId: dataSyncId,
                        embedVideoId: videoId
                    ),
                    "videoId": videoId,
                    "contentCheckOk": true,
                    "racyCheckOk": true
                ]
                let json = try await post(
                    endpoint: "player",
                    client: client,
                    body: body,
                    sendAuth: client.loginSupported,
                    timeout: 8
                )

                let status = InnerTubeParser.string(InnerTubeParser.dict(json["playabilityStatus"])?["status"]) ?? ""
                guard status == "OK" else {
                    let reason = InnerTubeParser.string(InnerTubeParser.dict(json["playabilityStatus"])?["reason"]) ?? status
                    lastError = InnerTubeError.unplayable("Client \(client.clientName): \(reason)")
                    continue
                }

                guard let streamingData = InnerTubeParser.dict(json["streamingData"]) else { continue }
                let expiresIn = Double(InnerTubeParser.string(streamingData["expiresInSeconds"]) ?? "21600") ?? 21600
                let videoDetails = InnerTubeParser.dict(json["videoDetails"])
                let detailTitle = InnerTubeParser.string(videoDetails?["title"])
                let detailAuthor = InnerTubeParser.string(videoDetails?["author"])
                let detailDuration = Double(InnerTubeParser.string(videoDetails?["lengthSeconds"]) ?? "")
                let detailThumb = InnerTubeParser.bestThumbnail(videoDetails?["thumbnail"])

                // Gather macOS AVPlayer-compatible audio/mp4 adaptiveFormats first (zero ads, instant range seeking!)
                let adaptive = (InnerTubeParser.array(streamingData["adaptiveFormats"]) ?? []).compactMap { InnerTubeParser.dict($0) }
                let mp4Audio = adaptive.filter { fmt in
                    let mime = InnerTubeParser.string(fmt["mimeType"]) ?? ""
                    let urlStr = InnerTubeParser.string(fmt["url"]) ?? ""
                    return mime.hasPrefix("audio/mp4") && !urlStr.isEmpty
                }

                let sortedCandidates: [[String: Any]]
                switch quality {
                case .low:
                    sortedCandidates = mp4Audio.sorted { ($0["bitrate"] as? Int ?? 0) < ($1["bitrate"] as? Int ?? 0) }
                case .auto, .high:
                    sortedCandidates = mp4Audio.sorted { ($0["bitrate"] as? Int ?? 0) > ($1["bitrate"] as? Int ?? 0) }
                }

                for fmt in sortedCandidates {
                    guard let urlStr = InnerTubeParser.string(fmt["url"]), let url = URL(string: urlStr) else { continue }
                    let declaredLen = Int64(InnerTubeParser.string(fmt["contentLength"]) ?? "") ?? 0
                    if let probedLength = await probeStreamURL(url, userAgent: client.userAgent, knownLength: declaredLen) {
                        let bitrate = (fmt["bitrate"] as? Int) ?? 128000
                        let mime = InnerTubeParser.string(fmt["mimeType"]) ?? "audio/mp4"
                        let approxMs = Double(InnerTubeParser.string(fmt["approxDurationMs"]) ?? "")
                        let dur = detailDuration ?? (approxMs.map { $0 / 1000.0 })
                        let formatContentLen = declaredLen > 0 ? declaredLen : (probedLength > 0 ? probedLength : nil)
                        let kbps = max(bitrate / 1000, 48)
                        let label = kbps >= 220 ? "AAC 256k" : (kbps >= 100 ? "AAC 128k" : "HE-AAC \(kbps)k")

                        let resolved = ResolvedAudioStream(
                            videoId: videoId,
                            url: url,
                            mimeType: mime,
                            bitrate: bitrate,
                            contentLength: formatContentLen,
                            qualityLabel: label,
                            durationSeconds: dur,
                            userAgent: client.userAgent,
                            isHLS: false,
                            expiresAt: Date().addingTimeInterval(expiresIn - 300),
                            title: detailTitle,
                            author: detailAuthor,
                            thumbnailURL: detailThumb
                        )
                        streamCache[videoId] = resolved
                        return resolved
                    }
                }

                // Fallback to native HLS manifest if provided (macOS AVPlayer natively supports HLS!)
                if let hlsStr = InnerTubeParser.string(streamingData["hlsManifestUrl"]), let hlsURL = URL(string: hlsStr) {
                    let resolved = ResolvedAudioStream(
                        videoId: videoId,
                        url: hlsURL,
                        mimeType: "application/x-mpegURL",
                        bitrate: 128000,
                        contentLength: nil,
                        qualityLabel: "HLS AAC",
                        durationSeconds: detailDuration,
                        userAgent: client.userAgent,
                        isHLS: true,
                        expiresAt: Date().addingTimeInterval(expiresIn - 300),
                        title: detailTitle,
                        author: detailAuthor,
                        thumbnailURL: detailThumb
                    )
                    streamCache[videoId] = resolved
                    return resolved
                }
            } catch {
                lastError = error
                continue
            }
        }
        throw lastError
    }

    /// Probes real audio bytes PAST YouTube's 1.5 MB initial authorization window (ported from Convx AudioStreamProbe.kt)
    private func probeStreamURL(_ url: URL, userAgent: String, knownLength: Int64) async -> Int64? {
        let probeOffset: Int64 = 1_572_864
        let start: Int64 = knownLength > 16_384 ? min(probeOffset, knownLength - 16_384) : 0
        let end: Int64 = knownLength > 0 ? min(start + 65_535, knownLength - 1) : (start + 65_535)
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.httpMethod = "GET"
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (http.statusCode == 206 || http.statusCode == 200),
                  !data.isEmpty else { return nil }
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let totalStr = cr.components(separatedBy: "/").last,
               let total = Int64(totalStr), total > 0 {
                return total
            }
            return http.expectedContentLength > 0 ? http.expectedContentLength : 0
        } catch {
            return nil
        }
    }

    public func invalidateStreamCache(for videoId: String) {
        streamCache.removeValue(forKey: videoId)
    }
}
