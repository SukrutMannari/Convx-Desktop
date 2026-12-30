import Foundation

// MARK: - Spotify Free/Standard Account Models (Ported from Convx spotify/ module)

public struct SpotifySession: Codable, Sendable {
    public var spDc: String
    public var spKey: String?
    public var accessToken: String?
    public var clientId: String?
    public var expiresAtMs: Int64
    public var accountName: String?
    public var accountAvatarURL: String?

    public init(
        spDc: String,
        spKey: String? = nil,
        accessToken: String? = nil,
        clientId: String? = nil,
        expiresAtMs: Int64 = 0,
        accountName: String? = nil,
        accountAvatarURL: String? = nil
    ) {
        self.spDc = spDc
        self.spKey = spKey
        self.accessToken = accessToken
        self.clientId = clientId
        self.expiresAtMs = expiresAtMs
        self.accountName = accountName
        self.accountAvatarURL = accountAvatarURL
    }

    public var isTokenValid: Bool {
        guard let token = accessToken, !token.isEmpty else { return false }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return expiresAtMs > nowMs + 60_000
    }
}

public struct SpotifyInternalToken: Codable, Sendable {
    public let clientId: String
    public let accessToken: String
    public let accessTokenExpirationTimestampMs: Int64
    public let isAnonymous: Bool
}

public struct SpotifyUserProfile: Sendable {
    public let id: String
    public let displayName: String
    public let avatarURL: String?
}

public struct SpotifyPlaylistModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    public let ownerName: String?
    public let trackCount: Int?
    public let artworkURL: String?
    public let isLikedSongs: Bool

    public init(
        id: String,
        name: String,
        description: String? = nil,
        ownerName: String? = nil,
        trackCount: Int? = nil,
        artworkURL: String? = nil,
        isLikedSongs: Bool = false
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.ownerName = ownerName
        self.trackCount = trackCount
        self.artworkURL = artworkURL
        self.isLikedSongs = isLikedSongs
    }
}

public struct SpotifyTrackModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let artists: [String]
    public let albumName: String?
    public let durationSeconds: Int
    public let artworkURL: String?

    public var artistDisplay: String {
        let joined = artists.filter { !$0.isEmpty }.joined(separator: ", ")
        return joined.isEmpty ? "Unknown Artist" : joined
    }

    public var durationFormatted: String {
        guard durationSeconds > 0 else { return "" }
        return String(format: "%d:%02d", durationSeconds / 60, durationSeconds % 60)
    }
}

public enum SpotifyHomeItemKind: String, Sendable, Hashable {
    case playlist
    case album
    case artist
}

public struct SpotifyHomeItem: Identifiable, Hashable, Sendable {
    public var id: String { uri }
    public let uri: String
    public let kind: SpotifyHomeItemKind
    public let title: String
    public let artworkURL: String?

    public var spotifyId: String {
        uri.components(separatedBy: ":").last ?? uri
    }
}

public struct SpotifyHomeShelf: Identifiable, Sendable {
    public var id: String { "\(title):\(items.first?.uri ?? "")" }
    public let title: String
    public let items: [SpotifyHomeItem]
}

public struct SpotifyImportProgress: Sendable {
    public let sourceName: String
    public let current: Int
    public let total: Int
    public let matchedCount: Int
    public let isFinished: Bool

    public var fraction: Double {
        guard total > 0 else { return isFinished ? 1.0 : 0.0 }
        return min(1.0, Double(current) / Double(total))
    }
}
