import Foundation
import SwiftUI

// MARK: - Navigation & Sidebar

public enum SidebarDestination: Hashable, Identifiable {
    case home
    case explore
    case charts
    case radio
    case spotify
    case search
    case recentlyAdded
    case artists
    case albums
    case songs
    case favorites
    case downloaded
    case localMusic
    case history
    case localPlaylist(String)
    case remotePlaylist(PlaylistItem)

    public var id: String {
        switch self {
        case .home: return "home"
        case .explore: return "explore"
        case .charts: return "charts"
        case .radio: return "radio"
        case .spotify: return "spotify"
        case .search: return "search"
        case .recentlyAdded: return "recentlyAdded"
        case .artists: return "artists"
        case .albums: return "albums"
        case .songs: return "songs"
        case .favorites: return "favorites"
        case .downloaded: return "downloaded"
        case .localMusic: return "localMusic"
        case .history: return "history"
        case .localPlaylist(let id): return "localPlaylist:\(id)"
        case .remotePlaylist(let p): return "remotePlaylist:\(p.browseId)"
        }
    }
}

public enum DetailRoute: Hashable {
    case album(AlbumItem)
    case artist(ArtistItem)
    case playlist(PlaylistItem)
    case mood(MoodCategory)
    case localPlaylist(String)
    case spotifyPlaylist(SpotifyPlaylistModel)
}

public enum InspectorTab: String, CaseIterable, Identifiable {
    case lyrics = "Lyrics"
    case queue = "Playing Next"
    public var id: String { rawValue }
}

public enum SearchScopeFilter: String, CaseIterable, Identifiable {
    case all = "Top Results"
    case songs = "Songs"
    case albums = "Albums"
    case artists = "Artists"
    case playlists = "Playlists"
    case videos = "Videos"

    public var id: String { rawValue }

    /// InnerTube YouTube Music search filter params (matching Convx SearchFilter)
    public var innerTubeParams: String? {
        switch self {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
        case .videos: return "EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D"
        case .albums: return "EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D"
        case .artists: return "EgWKAQIgAWoKEAkQBRAKEAMQBA%3D%3D"
        case .playlists: return "EgeKAQQoAEABagoQAxAEEAoQCRAF"
        }
    }
}

// MARK: - Playback Enums

public enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one

    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    public var symbolName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }
}

public enum AudioQualityPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "Auto (Best Available)"
    case high = "High Quality (AAC 256/128)"
    case low = "Data Saver (HE-AAC 48k)"
    public var id: String { rawValue }
}

public enum AppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"
    case pureBlack = "Pure Black"

    public var id: String { rawValue }

    public var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark, .pureBlack: return .dark
        }
    }
}

public enum AccentTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleMusicRed = "Apple Music"
    case convxBlue = "Convx Blue"
    case dynamicArtwork = "Dynamic Artwork"
    case orchidPink = "Orchid"
    case emerald = "Emerald"
    case amber = "Amber"

    public var id: String { rawValue }

    public var baseColor: Color {
        switch self {
        case .appleMusicRed: return Color(red: 0.980, green: 0.176, blue: 0.282) // #FA2D48
        case .convxBlue: return Color(red: 0.322, green: 0.408, blue: 0.847) // #5268D8
        case .dynamicArtwork: return Color(red: 0.980, green: 0.176, blue: 0.282)
        case .orchidPink: return Color(red: 0.831, green: 0.369, blue: 0.690)
        case .emerald: return Color(red: 0.188, green: 0.820, blue: 0.345)
        case .amber: return Color(red: 1.0, green: 0.624, blue: 0.039)
        }
    }
}

public enum ConvxFontChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "SF Pro (macOS Default)"
    case chillax = "Chillax (Convx Display)"
    case outfit = "Outfit"
    case plusJakarta = "Plus Jakarta Sans"
    case googleSans = "Google Sans Flex"

    public var id: String { rawValue }
}

public enum LiquidGlassStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case clear = "Liquid Glass (Clear)"
    case tinted = "Liquid Glass (Tinted)"
    case classic = "Classic Frosted"
    public var id: String { rawValue }
}

public enum MiniPlayerBarStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleMusic = "Apple Music Floating Pill"
    case multiIcon = "Convx Multi-Icon Bar"
    case compact = "Minimal Capsule"
    public var id: String { rawValue }
}

// MARK: - Equalizer

public struct EQPreset: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let name: String
    /// 10 gains in dB (-12...+12) at 32, 64, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz
    public let bands: [Float]

    public static let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    public static let frequencyLabels: [String] = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]

    public static let builtIn: [EQPreset] = [
        EQPreset(id: "flat", name: "Flat", bands: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EQPreset(id: "bass_boost", name: "Bass Booster", bands: [6, 5, 4, 2.5, 1, 0, 0, 0, 0, 0]),
        EQPreset(id: "acoustic", name: "Acoustic", bands: [4.5, 4, 3.5, 1, 1.5, 1.5, 3, 3.5, 3, 2]),
        EQPreset(id: "electronic", name: "Electronic", bands: [4.5, 4, 1.5, 0, -1.5, 1.5, 1, 2, 4, 4.5]),
        EQPreset(id: "hip_hop", name: "Hip-Hop", bands: [5, 4.5, 1.5, 3, -1, -1, 1.5, -0.5, 2, 3]),
        EQPreset(id: "pop", name: "Pop", bands: [-1.5, -1, 0, 2, 4, 4, 2, 0, -1, -1.5]),
        EQPreset(id: "rock", name: "Rock", bands: [4.5, 3.5, 2.5, 0.5, -0.5, -1, 0.5, 2.5, 3.5, 4]),
        EQPreset(id: "jazz", name: "Jazz", bands: [3.5, 2.5, 1, 1.5, -1.5, -1.5, 0, 1.5, 3, 3.5]),
        EQPreset(id: "classical", name: "Classical", bands: [4, 3.5, 2.5, 2, -1, -1, 0, 2, 3, 3.5]),
        EQPreset(id: "vocal", name: "Vocal Booster", bands: [-1.5, -2.5, -2, 1, 3.5, 4, 3.5, 2, 0, -1.5]),
        EQPreset(id: "late_night", name: "Late Night", bands: [3, 2, 1, 2, 1.5, 1.5, 2, 1, 2, 1])
    ]
}

// MARK: - App Preferences

public struct ConvxPreferences: Codable, Sendable {
    public var appearance: AppearanceMode = .system
    public var accentTheme: AccentTheme = .appleMusicRed
    public var fontChoice: ConvxFontChoice = .system
    public var useChillaxWordmark: Bool = true
    public var glassStyle: LiquidGlassStyle = .clear
    public var miniPlayerStyle: MiniPlayerBarStyle = .appleMusic
    public var waveformSeekBar: Bool = false
    public var crossfadeSeconds: Double = 0.0
    public var audioQuality: AudioQualityPreference = .auto
    public var playbackSpeed: Double = 1.0
    public var normalizeVolume: Bool = true
    public var autoplayRadio: Bool = true
    public var animatedArtworkEnabled: Bool = true
    public var oneTapFullScreenLyrics: Bool = false
    public var wordLevelLyricsHighlight: Bool = true
    public var blurInactiveLyrics: Bool = true
    public var lyricsFontSize: Double = 28.0
    public var eqEnabled: Bool = false
    public var eqPresetId: String = "flat"
    public var eqBands: [Float] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    public var eqPreamp: Float = 0.0
    public var localMusicFolders: [String] = []
    public var regionCountryCode: String = "US"
}
