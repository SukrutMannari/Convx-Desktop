import Foundation

// MARK: - Core Music Models

public struct ArtistRef: Codable, Hashable, Sendable, Identifiable {
    public var id: String { browseId ?? name }
    public let name: String
    public let browseId: String?

    public init(name: String, browseId: String? = nil) {
        self.name = name
        self.browseId = browseId
    }
}

public struct AlbumRef: Codable, Hashable, Sendable, Identifiable {
    public var id: String { browseId }
    public let name: String
    public let browseId: String

    public init(name: String, browseId: String) {
        self.name = name
        self.browseId = browseId
    }
}

public struct Track: Codable, Hashable, Sendable, Identifiable {
    public let id: String // YouTube videoId or "local:<hash>"
    public var title: String
    public var artists: [ArtistRef]
    public var album: AlbumRef?
    public var durationSeconds: Int?
    public var thumbnailURL: String?
    public var isExplicit: Bool
    public var localFileURL: String?
    public var downloadedFileURL: String?
    public var audioQualityLabel: String?
    public var setVideoId: String? // For YT playlist removal/reordering
    public var addedAt: Date?

    public init(
        id: String,
        title: String,
        artists: [ArtistRef] = [],
        album: AlbumRef? = nil,
        durationSeconds: Int? = nil,
        thumbnailURL: String? = nil,
        isExplicit: Bool = false,
        localFileURL: String? = nil,
        downloadedFileURL: String? = nil,
        audioQualityLabel: String? = nil,
        setVideoId: String? = nil,
        addedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.album = album
        self.durationSeconds = durationSeconds
        self.thumbnailURL = thumbnailURL
        self.isExplicit = isExplicit
        self.localFileURL = localFileURL
        self.downloadedFileURL = downloadedFileURL
        self.audioQualityLabel = audioQualityLabel
        self.setVideoId = setVideoId
        self.addedAt = addedAt
    }

    public var artistDisplay: String {
        let joined = artists.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ")
        return joined.isEmpty ? "Unknown Artist" : joined
    }

    public var primaryArtistName: String {
        artists.first?.name ?? "Unknown Artist"
    }

    public var isLocal: Bool {
        localFileURL != nil
    }

    public var highResArtworkURL: URL? {
        guard let raw = thumbnailURL, !raw.isEmpty else { return nil }
        return URL(string: ArtworkURLHelper.highRes(raw, size: 600))
    }

    public var thumbnailSmallURL: URL? {
        guard let raw = thumbnailURL, !raw.isEmpty else { return nil }
        return URL(string: ArtworkURLHelper.highRes(raw, size: 226))
    }

    public var durationFormatted: String {
        guard let sec = durationSeconds, sec > 0 else { return "" }
        let m = sec / 60
        let s = sec % 60
        return String(format: "%d:%02d", m, s)
    }
}

public struct AlbumItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { browseId }
    public let browseId: String
    public let playlistId: String?
    public let title: String
    public let artists: [ArtistRef]
    public let year: String?
    public let thumbnailURL: String?
    public let isExplicit: Bool

    public var artistDisplay: String {
        let joined = artists.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ")
        return joined.isEmpty ? "Various Artists" : joined
    }

    public var artworkURL: URL? {
        guard let raw = thumbnailURL else { return nil }
        return URL(string: ArtworkURLHelper.highRes(raw, size: 544))
    }
}

public struct ArtistItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { browseId }
    public let browseId: String
    public let name: String
    public let subtitle: String?
    public let thumbnailURL: String?
    public let shuffleEndpointId: String?
    public let radioEndpointId: String?

    public var artworkURL: URL? {
        guard let raw = thumbnailURL else { return nil }
        return URL(string: ArtworkURLHelper.highRes(raw, size: 544))
    }
}

public struct PlaylistItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { browseId }
    public let browseId: String
    public let playlistId: String
    public let title: String
    public let author: String?
    public let songCountText: String?
    public let thumbnailURL: String?
    public let isLocal: Bool

    public var artworkURL: URL? {
        guard let raw = thumbnailURL else { return nil }
        return URL(string: ArtworkURLHelper.highRes(raw, size: 544))
    }
}

public enum BrowseCardItem: Hashable, Sendable, Identifiable {
    case song(Track)
    case album(AlbumItem)
    case artist(ArtistItem)
    case playlist(PlaylistItem)

    public var id: String {
        switch self {
        case .song(let t): return "song:\(t.id)"
        case .album(let a): return "album:\(a.browseId)"
        case .artist(let a): return "artist:\(a.browseId)"
        case .playlist(let p): return "playlist:\(p.browseId)"
        }
    }

    public var title: String {
        switch self {
        case .song(let t): return t.title
        case .album(let a): return a.title
        case .artist(let a): return a.name
        case .playlist(let p): return p.title
        }
    }

    public var subtitle: String {
        switch self {
        case .song(let t): return t.artistDisplay
        case .album(let a): return [a.artistDisplay, a.year].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ")
        case .artist(let a): return a.subtitle ?? "Artist"
        case .playlist(let p): return [p.author, p.songCountText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • ")
        }
    }

    public var artworkURL: URL? {
        switch self {
        case .song(let t): return t.highResArtworkURL
        case .album(let a): return a.artworkURL
        case .artist(let a): return a.artworkURL
        case .playlist(let p): return p.artworkURL
        }
    }

    public var isCircular: Bool {
        if case .artist = self { return true }
        return false
    }

    public var isExplicit: Bool {
        switch self {
        case .song(let t): return t.isExplicit
        case .album(let a): return a.isExplicit
        default: return false
        }
    }
}

public struct HomeChip: Hashable, Sendable, Identifiable {
    public var id: String { "\(browseId ?? ""):\(params ?? ""):\(title)" }
    public let title: String
    public let browseId: String?
    public let params: String?
    public let isSelected: Bool
}

public struct HomeSection: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let strapline: String?
    public let browseId: String?
    public let params: String?
    public let items: [BrowseCardItem]
    public let isQuickPicks: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        strapline: String? = nil,
        browseId: String? = nil,
        params: String? = nil,
        items: [BrowseCardItem],
        isQuickPicks: Bool = false
    ) {
        self.id = id
        self.title = title
        self.strapline = strapline
        self.browseId = browseId
        self.params = params
        self.items = items
        self.isQuickPicks = isQuickPicks
    }
}

public struct MoodCategory: Identifiable, Hashable, Sendable {
    public var id: String { "\(browseId):\(params ?? ""):\(title)" }
    public let title: String
    public let browseId: String
    public let params: String?
    public let stripeColorHex: UInt32
}

public struct HomeFeed: Sendable {
    public let chips: [HomeChip]
    public let sections: [HomeSection]
    public let continuation: String?
}

public struct ExploreFeed: Sendable {
    public let sections: [HomeSection]
    public let moodsAndGenres: [MoodCategory]
}

public struct AlbumDetail: Sendable {
    public let album: AlbumItem
    public let subtitle: String
    public let description: String?
    public let tracks: [Track]
    public let otherVersions: [AlbumItem]
    public let relatedSections: [HomeSection]
}

public struct PlaylistDetail: Sendable {
    public let playlist: PlaylistItem
    public let subtitle: String
    public let description: String?
    public let tracks: [Track]
    public let continuation: String?
}

public struct ArtistDetail: Sendable {
    public let artist: ArtistItem
    public let bannerURL: URL?
    public let description: String?
    public let subscriberCount: String?
    public let topSongs: [Track]
    public let sections: [HomeSection]
}

public struct SearchResultsBundle: Sendable {
    public let topResult: BrowseCardItem?
    public let topSubItems: [BrowseCardItem]
    public let sections: [HomeSection]
}

public struct LocalPlaylist: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var description: String
    public var trackIds: [String]
    public var createdAt: Date
    public var updatedAt: Date
    public var customArtworkURL: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        description: String = "",
        trackIds: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        customArtworkURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.trackIds = trackIds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.customArtworkURL = customArtworkURL
    }
}

public struct PlayHistoryEntry: Codable, Identifiable, Sendable {
    public let id: String
    public let trackId: String
    public let playedAt: Date
    public let playDurationSeconds: Double

    public init(id: String = UUID().uuidString, trackId: String, playedAt: Date = Date(), playDurationSeconds: Double = 0) {
        self.id = id
        self.trackId = trackId
        self.playedAt = playedAt
        self.playDurationSeconds = playDurationSeconds
    }
}

public struct AccountProfile: Codable, Sendable {
    public var name: String
    public var handle: String?
    public var email: String?
    public var avatarURL: String?
    public var cookie: String
    public var visitorData: String?
    public var dataSyncId: String?
}

public enum ArtworkURLHelper {
    /// Upgrades YouTube/Google lh3 thumbnails (e.g. w120-h120 -> w600-h600) cleanly for crisp Retina display.
    public static func highRes(_ url: String, size: Int = 600) -> String {
        if url.contains("lh3.googleusercontent.com") || url.contains("yt3.ggpht.com") {
            let pattern = "=w\\d+-h\\d+[^\\s]*"
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(url.startIndex..., in: url)
                if regex.firstMatch(in: url, range: range) != nil {
                    return regex.stringByReplacingMatches(
                        in: url,
                        range: range,
                        withTemplate: "=w\(size)-h\(size)-l90-rj"
                    )
                }
            }
            if let eqRange = url.range(of: "=s") {
                let prefix = String(url[..<eqRange.lowerBound])
                return "\(prefix)=w\(size)-h\(size)-l90-rj"
            }
        }
        if url.contains("i.ytimg.com/vi/") {
            return url
                .replacingOccurrences(of: "/hqdefault.jpg", with: "/maxresdefault.jpg")
                .replacingOccurrences(of: "/mqdefault.jpg", with: "/hqdefault.jpg")
        }
        return url
    }
}
