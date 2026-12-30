#![allow(dead_code)]

use serde::{Deserialize, Serialize};
use std::collections::HashMap;

// MARK: - Core Music Domain Models

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Hash)]
pub struct ArtistRef {
    pub name: String,
    pub browse_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Hash)]
pub struct AlbumRef {
    pub name: String,
    pub browse_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Track {
    pub id: String,
    pub title: String,
    pub artists: Vec<ArtistRef>,
    pub album: Option<AlbumRef>,
    pub duration_seconds: Option<u32>,
    pub thumbnail_url: Option<String>,
    pub is_explicit: bool,
    pub local_file_path: Option<String>,
    pub added_epoch_secs: Option<i64>,
}

impl Track {
    pub fn artist_display(&self) -> String {
        let joined: Vec<&str> = self
            .artists
            .iter()
            .map(|a| a.name.as_str())
            .filter(|s| !s.is_empty())
            .collect();
        if joined.is_empty() {
            "Unknown Artist".to_string()
        } else {
            joined.join(", ")
        }
    }

    pub fn primary_artist(&self) -> &str {
        self.artists
            .first()
            .map(|a| a.name.as_str())
            .unwrap_or("Unknown Artist")
    }

    pub fn is_local(&self) -> bool {
        self.local_file_path.is_some()
    }

    pub fn high_res_artwork(&self) -> Option<String> {
        self.thumbnail_url.as_deref().map(|u| upgrade_artwork_url(u, 544))
    }

    pub fn thumb_artwork(&self) -> Option<String> {
        self.thumbnail_url.as_deref().map(|u| upgrade_artwork_url(u, 226))
    }

    pub fn duration_formatted(&self) -> String {
        match self.duration_seconds {
            Some(sec) if sec > 0 => format!("{}:{:02}", sec / 60, sec % 60),
            _ => String::new(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct AlbumItem {
    pub browse_id: String,
    pub title: String,
    pub artists: Vec<ArtistRef>,
    pub year: Option<String>,
    pub thumbnail_url: Option<String>,
    pub is_explicit: bool,
}

impl AlbumItem {
    pub fn artist_display(&self) -> String {
        let joined: Vec<&str> = self.artists.iter().map(|a| a.name.as_str()).filter(|s| !s.is_empty()).collect();
        if joined.is_empty() { "Various Artists".into() } else { joined.join(", ") }
    }
    pub fn artwork(&self) -> Option<String> {
        self.thumbnail_url.as_deref().map(|u| upgrade_artwork_url(u, 544))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ArtistItem {
    pub browse_id: String,
    pub name: String,
    pub subtitle: Option<String>,
    pub thumbnail_url: Option<String>,
}

impl ArtistItem {
    pub fn artwork(&self) -> Option<String> {
        self.thumbnail_url.as_deref().map(|u| upgrade_artwork_url(u, 544))
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct PlaylistItem {
    pub browse_id: String,
    pub playlist_id: String,
    pub title: String,
    pub author: Option<String>,
    pub song_count_text: Option<String>,
    pub thumbnail_url: Option<String>,
}

impl PlaylistItem {
    pub fn artwork(&self) -> Option<String> {
        self.thumbnail_url.as_deref().map(|u| upgrade_artwork_url(u, 544))
    }
}

#[derive(Debug, Clone)]
pub enum BrowseCardItem {
    Song(Track),
    Album(AlbumItem),
    Artist(ArtistItem),
    Playlist(PlaylistItem),
}

impl BrowseCardItem {
    pub fn title(&self) -> &str {
        match self {
            Self::Song(t) => &t.title,
            Self::Album(a) => &a.title,
            Self::Artist(a) => &a.name,
            Self::Playlist(p) => &p.title,
        }
    }

    pub fn subtitle(&self) -> String {
        match self {
            Self::Song(t) => t.artist_display(),
            Self::Album(a) => match &a.year {
                Some(y) if !y.is_empty() => format!("{} • {}", a.artist_display(), y),
                _ => a.artist_display(),
            },
            Self::Artist(a) => a.subtitle.clone().unwrap_or_else(|| "Artist".into()),
            Self::Playlist(p) => p.author.clone().unwrap_or_else(|| "Playlist".into()),
        }
    }

    pub fn artwork_url(&self) -> Option<String> {
        match self {
            Self::Song(t) => t.high_res_artwork(),
            Self::Album(a) => a.artwork(),
            Self::Artist(a) => a.artwork(),
            Self::Playlist(p) => p.artwork(),
        }
    }

    pub fn is_circular(&self) -> bool {
        matches!(self, Self::Artist(_))
    }
}

#[derive(Debug, Clone)]
pub struct HomeChip {
    pub title: String,
    pub params: Option<String>,
    pub is_selected: bool,
}

#[derive(Debug, Clone)]
pub struct HomeSection {
    pub title: String,
    pub strapline: Option<String>,
    pub items: Vec<BrowseCardItem>,
    pub is_quick_picks: bool,
}

#[derive(Debug, Clone)]
pub struct MoodCategory {
    pub title: String,
    pub browse_id: String,
    pub params: Option<String>,
    pub stripe_rgb: [u8; 3],
}

#[derive(Debug, Clone)]
pub struct HomeFeed {
    pub chips: Vec<HomeChip>,
    pub sections: Vec<HomeSection>,
    pub continuation: Option<String>,
}

#[derive(Debug, Clone)]
pub struct ExploreFeed {
    pub sections: Vec<HomeSection>,
    pub moods: Vec<MoodCategory>,
}

#[derive(Debug, Clone)]
pub struct AlbumDetail {
    pub album: AlbumItem,
    pub subtitle: String,
    pub description: Option<String>,
    pub tracks: Vec<Track>,
    pub related: Vec<HomeSection>,
}

#[derive(Debug, Clone)]
pub struct PlaylistDetail {
    pub playlist: PlaylistItem,
    pub subtitle: String,
    pub description: Option<String>,
    pub tracks: Vec<Track>,
}

#[derive(Debug, Clone)]
pub struct ArtistDetail {
    pub artist: ArtistItem,
    pub banner_url: Option<String>,
    pub description: Option<String>,
    pub subscriber_count: Option<String>,
    pub top_songs: Vec<Track>,
    pub sections: Vec<HomeSection>,
}

#[derive(Debug, Clone)]
pub struct SearchResults {
    pub top_result: Option<BrowseCardItem>,
    pub top_sub_items: Vec<BrowseCardItem>,
    pub sections: Vec<HomeSection>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SearchScope {
    All,
    Songs,
    Albums,
    Artists,
    Playlists,
    Videos,
}

impl SearchScope {
    pub const ALL: &'static [SearchScope] = &[
        Self::All,
        Self::Songs,
        Self::Albums,
        Self::Artists,
        Self::Playlists,
        Self::Videos,
    ];

    pub fn label(&self) -> &'static str {
        match self {
            Self::All => "Top Results",
            Self::Songs => "Songs",
            Self::Albums => "Albums",
            Self::Artists => "Artists",
            Self::Playlists => "Playlists",
            Self::Videos => "Videos",
        }
    }

    pub fn params(&self) -> Option<&'static str> {
        match self {
            Self::All => None,
            Self::Songs => Some("EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"),
            Self::Videos => Some("EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D"),
            Self::Albums => Some("EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D"),
            Self::Artists => Some("EgWKAQIgAWoKEAkQBRAKEAMQBA%3D%3D"),
            Self::Playlists => Some("EgeKAQQoAEABagoQAxAEEAoQCRAF"),
        }
    }
}

// MARK: - Lyrics Models (Apple Music TTML Word-Level + LRCLIB)

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VoiceSide {
    Leading,
    Trailing,
}

#[derive(Debug, Clone)]
pub struct LyricWord {
    pub start_sec: f64,
    pub end_sec: f64,
    pub text: String,
}

#[derive(Debug, Clone)]
pub struct LyricLine {
    pub start_sec: f64,
    pub end_sec: Option<f64>,
    pub text: String,
    pub words: Vec<LyricWord>,
    pub background_text: Option<String>,
    pub voice_side: VoiceSide,
    pub is_instrumental: bool,
}

#[derive(Debug, Clone)]
pub struct LoadedLyrics {
    pub track_id: String,
    pub provider: String,
    pub is_synced: bool,
    pub is_word_synced: bool,
    pub lines: Vec<LyricLine>,
}

// MARK: - Spotify Free/Standard Models

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SpotifySession {
    pub sp_dc: String,
    pub access_token: Option<String>,
    pub client_id: Option<String>,
    pub expires_at_ms: i64,
    pub account_name: Option<String>,
    pub account_avatar_url: Option<String>,
}

#[derive(Debug, Clone)]
pub struct SpotifyPlaylist {
    pub id: String,
    pub name: String,
    pub owner_name: Option<String>,
    pub track_count: Option<u32>,
    pub artwork_url: Option<String>,
    pub is_liked_songs: bool,
}

#[derive(Debug, Clone)]
pub struct SpotifyTrack {
    pub id: String,
    pub title: String,
    pub artists: Vec<String>,
    pub album_name: Option<String>,
    pub duration_seconds: u32,
    pub artwork_url: Option<String>,
}

impl SpotifyTrack {
    pub fn artist_display(&self) -> String {
        if self.artists.is_empty() { "Unknown Artist".into() } else { self.artists.join(", ") }
    }
    pub fn duration_formatted(&self) -> String {
        if self.duration_seconds == 0 { String::new() } else { format!("{}:{:02}", self.duration_seconds / 60, self.duration_seconds % 60) }
    }
}

#[derive(Debug, Clone)]
pub struct SpotifyHomeItem {
    pub uri: String,
    pub kind: String,
    pub title: String,
    pub artwork_url: Option<String>,
}

impl SpotifyHomeItem {
    pub fn spotify_id(&self) -> &str {
        self.uri.rsplit(':').next().unwrap_or(&self.uri)
    }
}

#[derive(Debug, Clone)]
pub struct SpotifyHomeShelf {
    pub title: String,
    pub items: Vec<SpotifyHomeItem>,
}

// MARK: - Local Library, Playlists, Accounts & Preferences

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LocalPlaylist {
    pub id: String,
    pub name: String,
    pub description: String,
    pub track_ids: Vec<String>,
    pub created_epoch: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlayHistoryEntry {
    pub track_id: String,
    pub played_at_epoch: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct YouTubeAccount {
    pub name: String,
    pub handle: Option<String>,
    pub avatar_url: Option<String>,
    pub cookie: String,
    pub visitor_data: Option<String>,
    pub data_sync_id: Option<String>,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum RepeatMode {
    Off,
    All,
    One,
}

impl RepeatMode {
    pub fn next(self) -> Self {
        match self {
            Self::Off => Self::All,
            Self::All => Self::One,
            Self::One => Self::Off,
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum AudioQuality {
    Auto,
    High,
    Low,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum ThemeMode {
    Dark,
    Light,
    PureBlack,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum AccentStyle {
    AppleMusicRed,
    ConvxBlue,
    DynamicArtwork,
    Emerald,
    Orchid,
}

impl AccentStyle {
    pub fn rgb(self) -> [u8; 3] {
        match self {
            Self::AppleMusicRed => [250, 45, 72], // #FA2D48
            Self::ConvxBlue => [82, 104, 216],    // #5268D8
            Self::DynamicArtwork => [250, 45, 72],
            Self::Emerald => [48, 209, 88],
            Self::Orchid => [212, 94, 176],
        }
    }
    pub fn label(self) -> &'static str {
        match self {
            Self::AppleMusicRed => "Apple Music Crimson",
            Self::ConvxBlue => "Convx Blue",
            Self::DynamicArtwork => "Dynamic Artwork",
            Self::Emerald => "Emerald",
            Self::Orchid => "Orchid",
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub enum FontStyle {
    SystemClean,
    Chillax,
    Outfit,
    PlusJakarta,
    GoogleSans,
}

impl FontStyle {
    pub fn label(self) -> &'static str {
        match self {
            Self::SystemClean => "Clean Sans (SF-Style)",
            Self::Chillax => "Chillax (Convx Display)",
            Self::Outfit => "Outfit",
            Self::PlusJakarta => "Plus Jakarta Sans",
            Self::GoogleSans => "Google Sans Flex",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Preferences {
    pub theme: ThemeMode,
    pub accent: AccentStyle,
    pub font: FontStyle,
    pub glass_opacity: f32,
    pub waveform_seek_bar: bool,
    pub crossfade_seconds: f32,
    pub audio_quality: AudioQuality,
    pub playback_speed: f32,
    pub autoplay_radio: bool,
    pub word_level_lyrics: bool,
    pub eq_enabled: bool,
    pub eq_preset: String,
    pub eq_preamp_db: f32,
    pub eq_bands_db: [f32; 10],
    pub local_music_folders: Vec<String>,
    pub country_code: String,
}

impl Default for Preferences {
    fn default() -> Self {
        Self {
            theme: ThemeMode::Dark,
            accent: AccentStyle::AppleMusicRed,
            font: FontStyle::GoogleSans,
            glass_opacity: 0.78,
            waveform_seek_bar: false,
            crossfade_seconds: 0.0,
            audio_quality: AudioQuality::Auto,
            playback_speed: 1.0,
            autoplay_radio: true,
            word_level_lyrics: true,
            eq_enabled: false,
            eq_preset: "Flat".into(),
            eq_preamp_db: 0.0,
            eq_bands_db: [0.0; 10],
            local_music_folders: Vec::new(),
            country_code: "US".into(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct LibrarySnapshot {
    pub tracks: HashMap<String, Track>,
    pub liked_track_ids: Vec<String>,
    pub saved_albums: Vec<AlbumItem>,
    pub saved_artists: Vec<ArtistItem>,
    pub local_playlists: Vec<LocalPlaylist>,
    pub history: Vec<PlayHistoryEntry>,
    pub play_counts: HashMap<String, u32>,
    pub recent_searches: Vec<String>,
    pub preferences: Preferences,
    pub youtube_account: Option<YouTubeAccount>,
    pub spotify_session: Option<SpotifySession>,
}

pub const EQ_FREQS: [f32; 10] = [
    32.0, 64.0, 125.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0,
];
pub const EQ_LABELS: [&str; 10] = [
    "32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K",
];

pub fn eq_presets() -> &'static [(&'static str, [f32; 10])] {
    &[
        ("Flat", [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
        ("Bass Booster", [6.0, 5.0, 4.0, 2.5, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
        ("Acoustic", [4.5, 4.0, 3.5, 1.0, 1.5, 1.5, 3.0, 3.5, 3.0, 2.0]),
        ("Electronic", [4.5, 4.0, 1.5, 0.0, -1.5, 1.5, 1.0, 2.0, 4.0, 4.5]),
        ("Hip-Hop", [5.0, 4.5, 1.5, 3.0, -1.0, -1.0, 1.5, -0.5, 2.0, 3.0]),
        ("Pop", [-1.5, -1.0, 0.0, 2.0, 4.0, 4.0, 2.0, 0.0, -1.0, -1.5]),
        ("Rock", [4.5, 3.5, 2.5, 0.5, -0.5, -1.0, 0.5, 2.5, 3.5, 4.0]),
        ("Jazz", [3.5, 2.5, 1.0, 1.5, -1.5, -1.5, 0.0, 1.5, 3.0, 3.5]),
        ("Classical", [4.0, 3.5, 2.5, 2.0, -1.0, -1.0, 0.0, 2.0, 3.0, 3.5]),
        ("Vocal Booster", [-1.5, -2.5, -2.0, 1.0, 3.5, 4.0, 3.5, 2.0, 0.0, -1.5]),
        ("Late Night", [3.0, 2.0, 1.0, 2.0, 1.5, 1.5, 2.0, 1.0, 2.0, 1.0]),
    ]
}

pub fn upgrade_artwork_url(url: &str, size: u32) -> String {
    if url.contains("lh3.googleusercontent.com") || url.contains("yt3.ggpht.com") {
        if let Ok(re) = regex::Regex::new(r"=w\d+-h\d+[^\s]*") {
            if re.is_match(url) {
                return re.replace(url, format!("=w{size}-h{size}-l90-rj")).to_string();
            }
        }
        if let Some(idx) = url.find("=s") {
            return format!("{}=w{size}-h{size}-l90-rj", &url[..idx]);
        }
    }
    url.to_string()
}

pub fn format_time(sec: f64) -> String {
    if !sec.is_finite() || sec < 0.0 {
        return "0:00".into();
    }
    let total = sec as u64;
    let h = total / 3600;
    let m = (total % 3600) / 60;
    let s = total % 60;
    if h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m}:{s:02}")
    }
}
