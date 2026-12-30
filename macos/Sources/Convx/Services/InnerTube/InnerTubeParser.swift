import Foundation

// MARK: - Dynamic JSON Traversal & YouTube Music Renderer Parsers

public enum InnerTubeParser {
    // MARK: Primitives

    public static func dict(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    public static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    public static func string(_ value: Any?) -> String? {
        value as? String
    }

    public static func runsText(_ obj: Any?) -> String? {
        guard let d = dict(obj) else { return nil }
        if let simple = string(d["simpleText"]), !simple.isEmpty { return simple }
        guard let runs = array(d["runs"]) else { return nil }
        let joined = runs.compactMap { dict($0)?["text"] as? String }.joined()
        return joined.isEmpty ? nil : joined
    }

    public static func runsList(_ obj: Any?) -> [[String: Any]] {
        guard let d = dict(obj), let runs = array(d["runs"]) else { return [] }
        return runs.compactMap { dict($0) }
    }

    public static func bestThumbnail(_ obj: Any?) -> String? {
        guard let d = dict(obj) else { return nil }
        // Direct thumbnails array or wrapped in musicThumbnailRenderer / croppedSquareThumbnailRenderer
        if let thumbs = array(d["thumbnails"]) {
            return thumbs.compactMap { dict($0)?["url"] as? String }.last
        }
        if let mtr = dict(d["musicThumbnailRenderer"]) {
            return bestThumbnail(mtr["thumbnail"])
        }
        if let cropped = dict(d["croppedSquareThumbnailRenderer"]) {
            return bestThumbnail(cropped["thumbnail"])
        }
        if let nested = dict(d["thumbnail"]) {
            return bestThumbnail(nested)
        }
        return nil
    }

    public static func parseDurationSeconds(_ text: String?) -> Int? {
        guard let raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        return nil
    }

    public static func isExplicitBadges(_ badgesObj: Any?) -> Bool {
        guard let badges = array(badgesObj) else { return false }
        for b in badges {
            if let iconType = dict(dict(dict(b)?["musicInlineBadgeRenderer"])?["icon"])?["iconType"] as? String,
               iconType == "MUSIC_EXPLICIT_BADGE" {
                return true
            }
        }
        return false
    }

    private static func browseEndpoint(_ nav: Any?) -> (browseId: String, pageType: String?, params: String?)? {
        guard let be = dict(dict(nav)?["browseEndpoint"]),
              let browseId = string(be["browseId"]), !browseId.isEmpty else { return nil }
        let pageType = string(
            dict(
                dict(be["browseEndpointContextSupportedConfigs"])?["browseEndpointContextMusicConfig"]
            )?["pageType"]
        )
        let params = string(be["params"])
        return (browseId, pageType, params)
    }

    private static func watchEndpoint(_ nav: Any?) -> (videoId: String?, playlistId: String?)? {
        guard let we = dict(dict(nav)?["watchEndpoint"]) else { return nil }
        let vid = string(we["videoId"])
        let pid = string(we["playlistId"])
        if vid == nil && pid == nil { return nil }
        return (vid, pid)
    }

    // MARK: - MusicTwoRowItemRenderer (Cards on Home, Explore, Artist, Album)

    public static func parseTwoRowItem(_ renderer: [String: Any]) -> BrowseCardItem? {
        guard let title = runsText(renderer["title"]), !title.isEmpty else { return nil }
        let thumb = bestThumbnail(renderer["thumbnailRenderer"])
        let explicit = isExplicitBadges(renderer["subtitleBadges"])
        let nav = renderer["navigationEndpoint"]
        let subtitleRuns = runsList(renderer["subtitle"])
        let subtitleText = runsText(renderer["subtitle"]) ?? ""

        // Check if it's a playable song/video card
        if let we = watchEndpoint(nav), let videoId = we.videoId, !videoId.isEmpty {
            let (artists, album, duration) = extractMetadataFromRuns(subtitleRuns)
            let fallbackArtists = artists.isEmpty ? parseArtistNamesFromSubtitle(subtitleText) : artists
            return .song(Track(
                id: videoId,
                title: title,
                artists: fallbackArtists,
                album: album,
                durationSeconds: duration,
                thumbnailURL: thumb,
                isExplicit: explicit
            ))
        }

        // Check browseEndpoint (Album, Artist, Playlist)
        if let be = browseEndpoint(nav) {
            let pageType = be.pageType ?? ""
            if pageType == "MUSIC_PAGE_TYPE_ALBUM" || be.browseId.hasPrefix("MPREb_") {
                let (artists, _, _) = extractMetadataFromRuns(subtitleRuns)
                let fallbackArtists = artists.isEmpty ? parseArtistNamesFromSubtitle(subtitleText, skipFirstTypeWord: true) : artists
                let year = extractYear(from: subtitleRuns)
                let playlistId = extractPlayPlaylistId(from: renderer)
                return .album(AlbumItem(
                    browseId: be.browseId,
                    playlistId: playlistId,
                    title: title,
                    artists: fallbackArtists,
                    year: year,
                    thumbnailURL: thumb,
                    isExplicit: explicit
                ))
            }
            if pageType == "MUSIC_PAGE_TYPE_ARTIST" || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL" || be.browseId.hasPrefix("UC") {
                return .artist(ArtistItem(
                    browseId: be.browseId,
                    name: title,
                    subtitle: subtitleText.isEmpty ? "Artist" : subtitleText,
                    thumbnailURL: thumb,
                    shuffleEndpointId: nil,
                    radioEndpointId: nil
                ))
            }
            if pageType == "MUSIC_PAGE_TYPE_PLAYLIST" || be.browseId.hasPrefix("VL") || be.browseId.hasPrefix("RD") {
                let pid = be.browseId.hasPrefix("VL") ? String(be.browseId.dropFirst(2)) : be.browseId
                return .playlist(PlaylistItem(
                    browseId: be.browseId,
                    playlistId: pid,
                    title: title,
                    author: subtitleText.isEmpty ? "YouTube Music" : subtitleText,
                    songCountText: nil,
                    thumbnailURL: thumb,
                    isLocal: false
                ))
            }
        }
        return nil
    }

    // MARK: - MusicResponsiveListItemRenderer (Songs, Album Tracks, Search Rows)

    public static func parseResponsiveListItem(
        _ renderer: [String: Any],
        defaultAlbum: AlbumRef? = nil,
        defaultArtists: [ArtistRef] = [],
        defaultThumb: String? = nil
    ) -> BrowseCardItem? {
        let flexColumns = (array(renderer["flexColumns"]) ?? []).compactMap {
            dict(dict($0)?["musicResponsiveListItemFlexColumnRenderer"])
        }
        guard let titleRunObj = flexColumns.first?["text"],
              let title = runsText(titleRunObj), !title.isEmpty else {
            return nil
        }

        let thumb = bestThumbnail(renderer["thumbnail"]) ?? defaultThumb
        let explicit = isExplicitBadges(renderer["badges"])
        let setVideoId = string(dict(renderer["playlistItemData"])?["playlistSetVideoId"])

        // Collect runs from secondary flexColumns (artists, album, duration, subtitle)
        var allSecondaryRuns: [[String: Any]] = []
        for col in flexColumns.dropFirst() {
            allSecondaryRuns.append(contentsOf: runsList(col["text"]))
        }
        let fixedColumns = (array(renderer["fixedColumns"]) ?? []).compactMap {
            dict(dict($0)?["musicResponsiveListItemFixedColumnRenderer"])
        }
        var fixedDuration: Int?
        for fc in fixedColumns {
            if let t = runsText(fc["text"]), let sec = parseDurationSeconds(t) {
                fixedDuration = sec
            }
        }

        // 1. Check direct videoId on playlistItemData or overlay play button or first flex column
        var videoId = string(dict(renderer["playlistItemData"])?["videoId"])
        if videoId == nil {
            let titleRuns = runsList(titleRunObj)
            for r in titleRuns {
                if let we = watchEndpoint(r["navigationEndpoint"]), let vid = we.videoId {
                    videoId = vid
                    break
                }
            }
        }
        if videoId == nil {
            let playNav = dict(dict(dict(dict(renderer["overlay"])?["musicItemThumbnailOverlayRenderer"])?["content"])?["musicPlayButtonRenderer"])?["playNavigationEndpoint"]
            if let we = watchEndpoint(playNav), let vid = we.videoId {
                videoId = vid
            }
        }

        if let videoId, !videoId.isEmpty {
            let (parsedArtists, parsedAlbum, runDuration) = extractMetadataFromRuns(allSecondaryRuns)
            let subtitleJoined = flexColumns.dropFirst().compactMap { runsText($0["text"]) }.joined(separator: " • ")
            let artists = !parsedArtists.isEmpty ? parsedArtists : (!defaultArtists.isEmpty ? defaultArtists : parseArtistNamesFromSubtitle(subtitleJoined, skipFirstTypeWord: true))
            return .song(Track(
                id: videoId,
                title: title,
                artists: artists,
                album: parsedAlbum ?? defaultAlbum,
                durationSeconds: fixedDuration ?? runDuration,
                thumbnailURL: thumb,
                isExplicit: explicit,
                setVideoId: setVideoId
            ))
        }

        // 2. Otherwise check navigationEndpoint for Album / Artist / Playlist
        if let be = browseEndpoint(renderer["navigationEndpoint"]) {
            let subtitleJoined = flexColumns.dropFirst().compactMap { runsText($0["text"]) }.joined(separator: " • ")
            let pageType = be.pageType ?? ""
            if pageType == "MUSIC_PAGE_TYPE_ALBUM" || be.browseId.hasPrefix("MPREb_") {
                let (parsedArtists, _, _) = extractMetadataFromRuns(allSecondaryRuns)
                let artists = parsedArtists.isEmpty ? parseArtistNamesFromSubtitle(subtitleJoined, skipFirstTypeWord: true) : parsedArtists
                return .album(AlbumItem(
                    browseId: be.browseId,
                    playlistId: extractPlayPlaylistId(from: renderer),
                    title: title,
                    artists: artists,
                    year: extractYear(from: allSecondaryRuns),
                    thumbnailURL: thumb,
                    isExplicit: explicit
                ))
            }
            if pageType == "MUSIC_PAGE_TYPE_ARTIST" || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL" || be.browseId.hasPrefix("UC") {
                return .artist(ArtistItem(
                    browseId: be.browseId,
                    name: title,
                    subtitle: subtitleJoined.isEmpty ? "Artist" : subtitleJoined,
                    thumbnailURL: thumb,
                    shuffleEndpointId: nil,
                    radioEndpointId: nil
                ))
            }
            if pageType == "MUSIC_PAGE_TYPE_PLAYLIST" || be.browseId.hasPrefix("VL") {
                let pid = be.browseId.hasPrefix("VL") ? String(be.browseId.dropFirst(2)) : be.browseId
                return .playlist(PlaylistItem(
                    browseId: be.browseId,
                    playlistId: pid,
                    title: title,
                    author: subtitleJoined.isEmpty ? "YouTube Music" : subtitleJoined,
                    songCountText: nil,
                    thumbnailURL: thumb,
                    isLocal: false
                ))
            }
        }
        return nil
    }

    // MARK: - Section Parsers (Home / Explore / Artist / Search)

    public static func parseSection(_ contentObj: [String: Any]) -> (section: HomeSection?, moods: [MoodCategory]) {
        // 1. musicCarouselShelfRenderer
        if let carousel = dict(contentObj["musicCarouselShelfRenderer"]) {
            let hdr = dict(dict(carousel["header"])?["musicCarouselShelfBasicHeaderRenderer"])
            let title = runsText(hdr?["title"]) ?? ""
            let strapline = runsText(hdr?["strapline"])
            let moreNav = dict(dict(hdr?["moreContentButton"])?["buttonRenderer"])?["navigationEndpoint"]
            let moreBrowse = browseEndpoint(moreNav)
            let rawContents = array(carousel["contents"]) ?? []

            // Check if this carousel holds Mood & Genre navigation buttons
            var moods: [MoodCategory] = []
            var items: [BrowseCardItem] = []
            var responsiveCount = 0

            for entry in rawContents {
                guard let eDict = dict(entry) else { continue }
                if let navBtn = dict(eDict["musicNavigationButtonRenderer"]) {
                    if let m = parseMoodButton(navBtn) { moods.append(m) }
                } else if let twoRow = dict(eDict["musicTwoRowItemRenderer"]),
                          let parsed = parseTwoRowItem(twoRow) {
                    items.append(parsed)
                } else if let resp = dict(eDict["musicResponsiveListItemRenderer"]),
                          let parsed = parseResponsiveListItem(resp) {
                    responsiveCount += 1
                    items.append(parsed)
                }
            }

            if !moods.isEmpty {
                return (nil, moods)
            }
            guard !items.isEmpty else { return (nil, []) }
            let isQuickPicks = responsiveCount > 0 && responsiveCount >= items.count / 2
            return (HomeSection(
                title: title.isEmpty ? "Recommended" : title,
                strapline: strapline,
                browseId: moreBrowse?.browseId,
                params: moreBrowse?.params,
                items: items,
                isQuickPicks: isQuickPicks
            ), [])
        }

        // 2. musicShelfRenderer
        if let shelf = dict(contentObj["musicShelfRenderer"]) {
            let title = runsText(shelf["title"]) ?? ""
            let rawContents = array(shelf["contents"]) ?? []
            let items: [BrowseCardItem] = rawContents.compactMap { entry in
                guard let resp = dict(dict(entry)?["musicResponsiveListItemRenderer"]) else { return nil }
                return parseResponsiveListItem(resp)
            }
            guard !items.isEmpty else { return (nil, []) }
            return (HomeSection(
                title: title.isEmpty ? "Songs" : title,
                items: items,
                isQuickPicks: true
            ), [])
        }

        // 3. gridRenderer
        if let grid = dict(contentObj["gridRenderer"]) {
            let title = runsText(dict(dict(grid["header"])?["gridHeaderRenderer"])?["title"]) ?? ""
            let rawItems = array(grid["items"]) ?? []
            var moods: [MoodCategory] = []
            var items: [BrowseCardItem] = []
            for entry in rawItems {
                guard let eDict = dict(entry) else { continue }
                if let navBtn = dict(eDict["musicNavigationButtonRenderer"]), let m = parseMoodButton(navBtn) {
                    moods.append(m)
                } else if let twoRow = dict(eDict["musicTwoRowItemRenderer"]), let parsed = parseTwoRowItem(twoRow) {
                    items.append(parsed)
                }
            }
            if !moods.isEmpty { return (nil, moods) }
            guard !items.isEmpty else { return (nil, []) }
            return (HomeSection(title: title.isEmpty ? "Browse" : title, items: items), [])
        }

        return (nil, [])
    }

    public static func parseMoodButton(_ renderer: [String: Any]) -> MoodCategory? {
        guard let title = runsText(renderer["buttonText"]), !title.isEmpty,
              let be = browseEndpoint(renderer["clickCommand"]) else { return nil }
        let colorVal = (dict(renderer["solid"])?["leftStripeColor"] as? NSNumber)?.uint32Value ?? 0xFFFA2D48
        return MoodCategory(title: title, browseId: be.browseId, params: be.params, stripeColorHex: colorVal)
    }

    public static func parseCardShelf(_ card: [String: Any]) -> (top: BrowseCardItem?, subItems: [BrowseCardItem]) {
        let title = runsText(card["title"]) ?? ""
        let subtitle = runsText(card["subtitle"]) ?? ""
        let subtitleRuns = runsList(card["subtitle"])
        let thumb = bestThumbnail(card["thumbnail"])
        let onTap = card["onTap"]
        var top: BrowseCardItem?

        if !title.isEmpty {
            if let we = watchEndpoint(onTap), let vid = we.videoId {
                let (artists, album, duration) = extractMetadataFromRuns(subtitleRuns)
                let finalArtists = artists.isEmpty ? parseArtistNamesFromSubtitle(subtitle, skipFirstTypeWord: true) : artists
                top = .song(Track(id: vid, title: title, artists: finalArtists, album: album, durationSeconds: duration, thumbnailURL: thumb))
            } else if let be = browseEndpoint(onTap) {
                let pt = be.pageType ?? ""
                if pt == "MUSIC_PAGE_TYPE_ARTIST" || be.browseId.hasPrefix("UC") {
                    top = .artist(ArtistItem(browseId: be.browseId, name: title, subtitle: subtitle, thumbnailURL: thumb, shuffleEndpointId: nil, radioEndpointId: nil))
                } else if pt == "MUSIC_PAGE_TYPE_ALBUM" || be.browseId.hasPrefix("MPREb_") {
                    let (artists, _, _) = extractMetadataFromRuns(subtitleRuns)
                    top = .album(AlbumItem(browseId: be.browseId, playlistId: nil, title: title, artists: artists.isEmpty ? parseArtistNamesFromSubtitle(subtitle, skipFirstTypeWord: true) : artists, year: extractYear(from: subtitleRuns), thumbnailURL: thumb, isExplicit: false))
                } else {
                    let pid = be.browseId.hasPrefix("VL") ? String(be.browseId.dropFirst(2)) : be.browseId
                    top = .playlist(PlaylistItem(browseId: be.browseId, playlistId: pid, title: title, author: subtitle, songCountText: nil, thumbnailURL: thumb, isLocal: false))
                }
            }
        }

        let subItems = (array(card["contents"]) ?? []).compactMap { entry -> BrowseCardItem? in
            guard let resp = dict(dict(entry)?["musicResponsiveListItemRenderer"]) else { return nil }
            return parseResponsiveListItem(resp)
        }
        return (top, subItems)
    }

    // MARK: - PlaylistPanelVideoRenderer (Watch Next / Radio)

    public static func parsePlaylistPanelVideo(_ renderer: [String: Any]) -> Track? {
        guard let videoId = string(renderer["videoId"]), !videoId.isEmpty,
              let title = runsText(renderer["title"]), !title.isEmpty else { return nil }
        let bylineRuns = runsList(renderer["longBylineText"]) + runsList(renderer["shortBylineText"])
        let (artists, album, _) = extractMetadataFromRuns(bylineRuns)
        let fallbackArtistText = runsText(renderer["shortBylineText"]) ?? ""
        let finalArtists = artists.isEmpty ? parseArtistNamesFromSubtitle(fallbackArtistText) : artists
        let duration = parseDurationSeconds(runsText(renderer["lengthText"]))
        let thumb = bestThumbnail(renderer["thumbnail"])
        let explicit = isExplicitBadges(renderer["badges"])
        return Track(
            id: videoId,
            title: title,
            artists: finalArtists,
            album: album,
            durationSeconds: duration,
            thumbnailURL: thumb,
            isExplicit: explicit
        )
    }

    // MARK: - Helpers

    private static func extractMetadataFromRuns(_ runs: [[String: Any]]) -> (artists: [ArtistRef], album: AlbumRef?, duration: Int?) {
        var artists: [ArtistRef] = []
        var seenArtistNames = Set<String>()
        var album: AlbumRef?
        var duration: Int?

        for run in runs {
            guard let text = string(run["text"])?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { continue }
            if text == "•" || text == "," || text == "&" || text == " · " { continue }
            if let sec = parseDurationSeconds(text) {
                duration = sec
                continue
            }
            if let be = browseEndpoint(run["navigationEndpoint"]) {
                let pt = be.pageType ?? ""
                if pt == "MUSIC_PAGE_TYPE_ARTIST" || pt == "MUSIC_PAGE_TYPE_USER_CHANNEL" || be.browseId.hasPrefix("UC") {
                    if seenArtistNames.insert(text).inserted {
                        artists.append(ArtistRef(name: text, browseId: be.browseId))
                    }
                } else if pt == "MUSIC_PAGE_TYPE_ALBUM" || be.browseId.hasPrefix("MPREb_") {
                    album = AlbumRef(name: text, browseId: be.browseId)
                }
            }
        }
        return (artists, album, duration)
    }

    private static let ignoredTypePrefixes: Set<String> = [
        "song", "video", "album", "single", "ep", "playlist", "podcast", "episode", "artist"
    ]

    private static func parseArtistNamesFromSubtitle(_ subtitle: String, skipFirstTypeWord: Bool = false) -> [ArtistRef] {
        let parts = subtitle.components(separatedBy: "•").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var filtered = parts
        if skipFirstTypeWord, let first = filtered.first, ignoredTypePrefixes.contains(first.lowercased()) {
            filtered.removeFirst()
        }
        for part in filtered {
            if parseDurationSeconds(part) != nil { continue }
            let lower = part.lowercased()
            if lower.contains("views") || lower.contains("plays") || lower.contains("subscribers") || lower.contains("songs") { continue }
            if part.count == 4, Int(part) != nil { continue }
            return [ArtistRef(name: part)]
        }
        return []
    }

    private static func extractYear(from runs: [[String: Any]]) -> String? {
        for r in runs {
            if let t = string(r["text"])?.trimmingCharacters(in: .whitespaces),
               t.count == 4, let yr = Int(t), yr >= 1900 && yr <= 2100 {
                return t
            }
        }
        return nil
    }

    private static func extractPlayPlaylistId(from renderer: [String: Any]) -> String? {
        let overlay = dict(renderer["thumbnailOverlay"]) ?? dict(renderer["overlay"])
        let playNav = dict(dict(dict(overlay?["musicItemThumbnailOverlayRenderer"])?["content"])?["musicPlayButtonRenderer"])?["playNavigationEndpoint"]
        if let we = dict(dict(playNav)?["watchPlaylistEndpoint"]), let pid = string(we["playlistId"]) {
            return pid
        }
        if let we = dict(dict(playNav)?["watchEndpoint"]), let pid = string(we["playlistId"]) {
            return pid
        }
        return nil
    }

    public static func continuationToken(from obj: Any?) -> String? {
        guard let conts = array(obj) else { return nil }
        for c in conts {
            if let next = dict(dict(c)?["nextContinuationData"]), let tok = string(next["continuation"]) {
                return tok
            }
        }
        return nil
    }
}
