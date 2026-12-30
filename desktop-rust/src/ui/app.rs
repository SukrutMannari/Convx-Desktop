use crate::api::innertube::InnerTubeClient;
use crate::api::lyrics::LyricsClient;
use crate::api::spotify::SpotifyClient;
use crate::audio::engine::{AudioEngine, PlayerSnapshot};
use crate::models::*;
use crate::store::{download_track_offline, scan_local_folders, AppStorage, ArtworkManager, ArtworkPalette};
use crate::ui::theme::{apple_scrubber, install_fonts, paint_glass_pill, paint_mesh_gradient, waveform_scrubber, ConvxPalette};
use egui::{
    Align, Color32, Context, CornerRadius, FontFamily, FontId, Frame, Key, Layout, Margin, Pos2, Rect, RichText,
    ScrollArea, Sense, Stroke, StrokeKind, TextEdit, Ui, Vec2,
};
use parking_lot::Mutex;
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::runtime::Runtime;

// MARK: - Navigation & Background Event Bus

#[derive(Clone, PartialEq, Eq)]
pub enum NavTab {
    Home,
    Explore,
    Charts,
    Radio,
    Spotify,
    Search,
    RecentlyAdded,
    Artists,
    Albums,
    Songs,
    Favorites,
    Downloaded,
    LocalMusic,
    History,
    LocalPlaylist(String),
    RemotePlaylist(PlaylistItem),
    Settings,
}

#[derive(Clone)]
pub enum DetailPage {
    Album(AlbumItem, Option<AlbumDetail>, bool),
    Artist(ArtistItem, Option<ArtistDetail>, bool),
    Playlist(PlaylistItem, Option<PlaylistDetail>, bool),
    Mood(MoodCategory, Vec<HomeSection>, bool),
    SpotifyPlaylist(SpotifyPlaylist, Vec<SpotifyTrack>, bool),
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum InspectorMode {
    Lyrics,
    Queue,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum FullScreenPane {
    Lyrics,
    Queue,
    Ambient,
}

pub enum BgEvent {
    HomeLoaded(Result<HomeFeed, String>, bool),
    ExploreLoaded(Result<ExploreFeed, String>),
    ChartsLoaded(Result<Vec<HomeSection>, String>),
    SearchLoaded(Result<SearchResults, String>),
    AlbumLoaded(String, Result<AlbumDetail, String>),
    ArtistLoaded(String, Result<ArtistDetail, String>),
    PlaylistLoaded(String, Result<PlaylistDetail, String>),
    MoodLoaded(String, Result<(String, Vec<HomeSection>), String>),
    LyricsLoaded(String, Option<LoadedLyrics>),
    YouTubeConnected(Result<(String, Option<String>, Option<String>, Vec<PlaylistItem>), String>),
    SpotifyConnected(Result<SpotifySession, String>),
    SpotifyLibraryLoaded {
        playlists: Vec<SpotifyPlaylist>,
        liked_count: u32,
        shelves: Vec<SpotifyHomeShelf>,
        error: Option<String>,
    },
    SpotifyPlaylistTracksLoaded(String, Result<Vec<SpotifyTrack>, String>),
    SpotifyImportDone(String, Vec<Track>),
    DownloadFinished(String, Result<(), String>),
    LocalScanDone(Vec<Track>),
    Toast(String),
}

// MARK: - Main Ultra-Fast Rust Convx Application

pub struct ConvxApp {
    rt: Arc<Runtime>,
    yt: InnerTubeClient,
    lyrics_client: LyricsClient,
    spotify_client: SpotifyClient,
    engine: Arc<AudioEngine>,
    storage: AppStorage,
    library: LibrarySnapshot,
    artwork: ArtworkManager,

    // Async Event Channel
    tx: tokio::sync::mpsc::UnboundedSender<BgEvent>,
    rx: tokio::sync::mpsc::UnboundedReceiver<BgEvent>,

    // Navigation & Pages
    tab: NavTab,
    detail_stack: Vec<DetailPage>,

    // Cached Browse Feeds
    home_feed: Option<HomeFeed>,
    home_loading: bool,
    home_error: Option<String>,
    selected_chip: Option<String>,

    explore_feed: Option<ExploreFeed>,
    explore_loading: bool,

    charts_sections: Vec<HomeSection>,
    charts_loading: bool,

    // Search
    search_query: String,
    search_scope: SearchScope,
    search_results: Option<SearchResults>,
    search_loading: bool,

    // Spotify Free/Premium State
    spotify_playlists: Vec<SpotifyPlaylist>,
    spotify_home_shelves: Vec<SpotifyHomeShelf>,
    spotify_liked_count: u32,
    spotify_loading: bool,
    spotify_error: Option<String>,
    show_spotify_dialog: bool,
    spotify_cookie_input: String,
    spotify_importing: Option<String>,

    // YouTube Music Account Dialog
    show_yt_dialog: bool,
    yt_cookie_input: String,
    synced_yt_playlists: Vec<PlaylistItem>,

    // Local Library & Downloads
    local_tracks: Vec<Track>,
    downloaded_ids: HashSet<String>,
    download_progress: Arc<Mutex<HashMap<String, f32>>>,
    local_folder_input: String,
    library_filter: String,
    show_new_playlist_dialog: bool,
    new_playlist_name: String,

    // Player UI & Inspector & Full-Screen Mesh Player
    last_track_id: Option<String>,
    current_lyrics: Option<LoadedLyrics>,
    lyrics_loading: bool,
    show_inspector: bool,
    inspector_mode: InspectorMode,
    show_fullscreen: bool,
    fullscreen_pane: FullScreenPane,
    show_eq_popup: bool,
    #[allow(dead_code)]
    show_sleep_popup: bool,
    toast: Option<(String, Instant)>,

    // Font tracking
    applied_font: FontStyle,
}

impl ConvxApp {
    pub fn new(cc: &eframe::CreationContext<'_>, rt: Arc<Runtime>) -> Self {
        let storage = AppStorage::new();
        let library = storage.load();
        let downloaded_ids = storage.downloaded_ids();
        let yt = InnerTubeClient::new();
        let lyrics_client = LyricsClient::new();
        let spotify_client = SpotifyClient::new();

        // Configure saved sessions & EQ immediately
        if let Some(ref acct) = library.youtube_account {
            let ytc = yt.clone();
            let c = acct.cookie.clone();
            let vd = acct.visitor_data.clone();
            let ds = acct.data_sync_id.clone();
            let cc_code = library.preferences.country_code.clone();
            rt.spawn(async move {
                ytc.configure_session(Some(c), vd, ds, cc_code).await;
            });
        }
        if let Some(ref sp) = library.spotify_session {
            let sc = spotify_client.clone();
            let sp_clone = sp.clone();
            rt.spawn(async move {
                sc.configure(Some(&sp_clone)).await;
            });
        }

        let engine = AudioEngine::new(rt.handle().clone(), yt.clone(), storage.downloads_dir.clone());
        engine.eq_params.update(
            library.preferences.eq_enabled,
            library.preferences.eq_preamp_db,
            library.preferences.eq_bands_db,
        );
        engine.set_speed(library.preferences.playback_speed);
        engine.set_crossfade(library.preferences.crossfade_seconds);

        let artwork = ArtworkManager::new(rt.handle().clone(), storage.cache_dir.clone());
        install_fonts(&cc.egui_ctx, library.preferences.font);

        let (tx, rx) = tokio::sync::mpsc::unbounded_channel();

        let mut app = Self {
            rt,
            yt,
            lyrics_client,
            spotify_client,
            engine,
            storage,
            applied_font: library.preferences.font,
            library,
            artwork,
            tx,
            rx,
            tab: NavTab::Home,
            detail_stack: Vec::new(),
            home_feed: None,
            home_loading: false,
            home_error: None,
            selected_chip: None,
            explore_feed: None,
            explore_loading: false,
            charts_sections: Vec::new(),
            charts_loading: false,
            search_query: String::new(),
            search_scope: SearchScope::All,
            search_results: None,
            search_loading: false,
            spotify_playlists: Vec::new(),
            spotify_home_shelves: Vec::new(),
            spotify_liked_count: 0,
            spotify_loading: false,
            spotify_error: None,
            show_spotify_dialog: false,
            spotify_cookie_input: String::new(),
            spotify_importing: None,
            show_yt_dialog: false,
            yt_cookie_input: String::new(),
            synced_yt_playlists: Vec::new(),
            local_tracks: Vec::new(),
            downloaded_ids,
            download_progress: Arc::new(Mutex::new(HashMap::new())),
            local_folder_input: String::new(),
            library_filter: String::new(),
            show_new_playlist_dialog: false,
            new_playlist_name: String::new(),
            last_track_id: None,
            current_lyrics: None,
            lyrics_loading: false,
            show_inspector: false,
            inspector_mode: InspectorMode::Lyrics,
            show_fullscreen: false,
            fullscreen_pane: FullScreenPane::Lyrics,
            show_eq_popup: false,
            show_sleep_popup: false,
            toast: None,
        };

        app.load_home(None, false);
        if !app.library.preferences.local_music_folders.is_empty() {
            app.trigger_local_scan();
        }
        if app.library.spotify_session.is_some() {
            app.refresh_spotify();
        }
        app
    }

    fn save_library(&self) {
        self.storage.save(&self.library);
    }

    fn set_toast(&mut self, msg: impl Into<String>) {
        self.toast = Some((msg.into(), Instant::now() + Duration::from_secs(3)));
    }

    // MARK: - Async Loaders

    fn load_home(&mut self, params: Option<String>, append_cont: bool) {
        self.home_loading = true;
        self.home_error = None;
        let cont = if append_cont {
            self.home_feed.as_ref().and_then(|f| f.continuation.clone())
        } else {
            None
        };
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let res = yt.fetch_home(params.as_deref(), cont.as_deref()).await;
            let _ = tx.send(BgEvent::HomeLoaded(res, append_cont));
        });
    }

    fn load_explore(&mut self) {
        if self.explore_loading { return; }
        self.explore_loading = true;
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let _ = tx.send(BgEvent::ExploreLoaded(yt.fetch_explore().await));
        });
    }

    fn load_charts(&mut self) {
        if self.charts_loading { return; }
        self.charts_loading = true;
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let _ = tx.send(BgEvent::ChartsLoaded(yt.fetch_charts().await));
        });
    }

    fn run_search(&mut self) {
        let q = self.search_query.trim().to_string();
        if q.is_empty() { return; }
        self.library.recent_searches.retain(|s| !s.eq_ignore_ascii_case(&q));
        self.library.recent_searches.insert(0, q.clone());
        self.library.recent_searches.truncate(16);
        self.save_library();

        self.tab = NavTab::Search;
        self.detail_stack.clear();
        self.search_loading = true;
        let scope = self.search_scope;
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let _ = tx.send(BgEvent::SearchLoaded(yt.search(&q, scope).await));
        });
    }

    fn open_card(&mut self, item: BrowseCardItem) {
        match item {
            BrowseCardItem::Song(t) => self.play_single(t, None),
            BrowseCardItem::Album(a) => self.open_album(a),
            BrowseCardItem::Artist(a) => self.open_artist(a),
            BrowseCardItem::Playlist(p) => self.open_playlist(p),
        }
    }

    fn open_album(&mut self, album: AlbumItem) {
        let bid = album.browse_id.clone();
        self.detail_stack.push(DetailPage::Album(album, None, true));
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let _ = tx.send(BgEvent::AlbumLoaded(bid.clone(), yt.fetch_album(&bid).await));
        });
    }

    fn open_artist(&mut self, artist: ArtistItem) {
        let bid = artist.browse_id.clone();
        self.detail_stack.push(DetailPage::Artist(artist, None, true));
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let _ = tx.send(BgEvent::ArtistLoaded(bid.clone(), yt.fetch_artist(&bid).await));
        });
    }

    fn open_playlist(&mut self, playlist: PlaylistItem) {
        let bid = playlist.browse_id.clone();
        self.detail_stack.push(DetailPage::Playlist(playlist, None, true));
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let _ = tx.send(BgEvent::PlaylistLoaded(bid.clone(), yt.fetch_playlist(&bid).await));
        });
    }

    fn open_mood(&mut self, mood: MoodCategory) {
        let bid = mood.browse_id.clone();
        let params = mood.params.clone();
        self.detail_stack.push(DetailPage::Mood(mood, vec![], true));
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let _ = tx.send(BgEvent::MoodLoaded(bid.clone(), yt.fetch_browse(&bid, params.as_deref()).await));
        });
    }

    fn open_spotify_playlist(&mut self, pl: SpotifyPlaylist) {
        let pid = pl.id.clone();
        let is_liked = pl.is_liked_songs;
        self.detail_stack.push(DetailPage::SpotifyPlaylist(pl, vec![], true));
        let sp = self.spotify_client.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let res = if is_liked {
                sp.fetch_liked_songs().await
            } else {
                sp.fetch_playlist_tracks(&pid).await
            };
            let _ = tx.send(BgEvent::SpotifyPlaylistTracksLoaded(pid, res));
        });
    }

    fn play_single(&mut self, mut track: Track, queue: Option<Vec<Track>>) {
        track.added_epoch_secs.get_or_insert_with(|| chrono::Utc::now().timestamp());
        self.library.tracks.insert(track.id.clone(), track.clone());
        *self.library.play_counts.entry(track.id.clone()).or_insert(0) += 1;
        self.library.history.insert(0, PlayHistoryEntry {
            track_id: track.id.clone(),
            played_at_epoch: chrono::Utc::now().timestamp(),
        });
        self.library.history.truncate(400);
        self.save_library();

        self.engine.play_track(
            track,
            queue,
            self.library.preferences.audio_quality,
            self.library.preferences.autoplay_radio,
        );
    }

    fn play_list(&mut self, tracks: Vec<Track>, start_at: usize, shuffled: bool) {
        if tracks.is_empty() { return; }
        for t in &tracks {
            let mut copy = t.clone();
            copy.added_epoch_secs.get_or_insert_with(|| chrono::Utc::now().timestamp());
            self.library.tracks.insert(copy.id.clone(), copy);
        }
        self.save_library();
        self.engine.play_queue(
            tracks,
            start_at,
            shuffled,
            self.library.preferences.audio_quality,
            self.library.preferences.autoplay_radio,
        );
    }

    fn toggle_like(&mut self, track: &Track) {
        let mut copy = track.clone();
        copy.added_epoch_secs.get_or_insert_with(|| chrono::Utc::now().timestamp());
        self.library.tracks.insert(copy.id.clone(), copy);
        let liked = if let Some(pos) = self.library.liked_track_ids.iter().position(|id| id == &track.id) {
            self.library.liked_track_ids.remove(pos);
            false
        } else {
            self.library.liked_track_ids.insert(0, track.id.clone());
            true
        };
        self.save_library();
        if self.library.youtube_account.is_some() && !track.is_local() {
            let yt = self.yt.clone();
            let vid = track.id.clone();
            self.rt.spawn(async move { yt.like_track(&vid, liked).await; });
        }
    }

    fn trigger_download(&mut self, track: Track) {
        if track.is_local() || self.downloaded_ids.contains(&track.id) { return; }
        self.library.tracks.insert(track.id.clone(), track.clone());
        self.save_library();
        let yt = self.yt.clone();
        let quality = self.library.preferences.audio_quality;
        let dir = self.storage.downloads_dir.clone();
        let prog = self.download_progress.clone();
        let tx = self.tx.clone();
        let tid = track.id.clone();
        let title = track.title.clone();
        self.set_toast(format!("Downloading \"{title}\"..."));
        self.rt.spawn(async move {
            let res = download_track_offline(yt, track, quality, dir, prog).await.map(|_| ());
            let _ = tx.send(BgEvent::DownloadFinished(tid, res));
        });
    }

    fn trigger_local_scan(&mut self) {
        let folders = self.library.preferences.local_music_folders.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let found = tokio::task::spawn_blocking(move || scan_local_folders(&folders))
                .await
                .unwrap_or_default();
            let _ = tx.send(BgEvent::LocalScanDone(found));
        });
    }

    fn refresh_spotify(&mut self) {
        if self.spotify_loading { return; }
        self.spotify_loading = true;
        self.spotify_error = None;
        let sp = self.spotify_client.clone();
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            let pl = sp.fetch_playlists().await;
            let liked = sp.fetch_liked_count().await.unwrap_or(0);
            let home = sp.fetch_home_feed().await.unwrap_or_default();
            match pl {
                Ok(playlists) => {
                    let _ = tx.send(BgEvent::SpotifyLibraryLoaded {
                        playlists,
                        liked_count: liked,
                        shelves: home,
                        error: None,
                    });
                }
                Err(e) => {
                    let _ = tx.send(BgEvent::SpotifyLibraryLoaded {
                        playlists: vec![],
                        liked_count: liked,
                        shelves: home,
                        error: Some(e),
                    });
                }
            }
        });
    }

    fn start_spotify_import(&mut self, pl: SpotifyPlaylist) {
        self.spotify_importing = Some(pl.name.clone());
        self.set_toast(format!("Importing \"{}\" from Spotify...", pl.name));
        let sp = self.spotify_client.clone();
        let yt = self.yt.clone();
        let tx = self.tx.clone();
        let name = pl.name.clone();
        self.rt.spawn(async move {
            let tracks = if pl.is_liked_songs {
                sp.fetch_liked_songs().await
            } else {
                sp.fetch_playlist_tracks(&pl.id).await
            };
            match tracks {
                Ok(sp_tracks) => {
                    let mut matched = Vec::new();
                    for spt in sp_tracks {
                        if let Some(yt_track) = sp.match_to_youtube(&spt, &yt).await {
                            matched.push(yt_track);
                        }
                    }
                    let _ = tx.send(BgEvent::SpotifyImportDone(name, matched));
                }
                Err(e) => {
                    let _ = tx.send(BgEvent::Toast(format!("Spotify import error: {e}")));
                }
            }
        });
    }

    fn play_spotify_track(&mut self, sp_track: SpotifyTrack, rest: Vec<SpotifyTrack>) {
        self.set_toast(format!("Matching \"{}\" ad-free...", sp_track.title));
        let sp = self.spotify_client.clone();
        let yt = self.yt.clone();
        let engine = self.engine.clone();
        let quality = self.library.preferences.audio_quality;
        let tx = self.tx.clone();
        self.rt.spawn(async move {
            if let Some(first) = sp.match_to_youtube(&sp_track, &yt).await {
                engine.play_track(first, None, quality, false);
                for next_sp in rest.into_iter().take(10) {
                    if let Some(next_yt) = sp.match_to_youtube(&next_sp, &yt).await {
                        engine.add_to_queue(next_yt);
                    }
                }
            } else {
                let _ = tx.send(BgEvent::Toast(format!("No audio match found for \"{}\"", sp_track.title)));
            }
        });
    }

    fn process_events(&mut self, snap: &PlayerSnapshot) {
        // Detect track change -> fetch Apple Music TTML word-synced lyrics!
        let cur_id = snap.current_track.as_ref().map(|t| t.id.clone());
        if cur_id != self.last_track_id {
            self.last_track_id = cur_id.clone();
            self.current_lyrics = None;
            if let Some(track) = snap.current_track.clone() {
                self.lyrics_loading = true;
                let lc = self.lyrics_client.clone();
                let yt = self.yt.clone();
                let tx = self.tx.clone();
                let tid = track.id.clone();
                self.rt.spawn(async move {
                    let loaded = lc.fetch_lyrics(&track, &yt).await;
                    let _ = tx.send(BgEvent::LyricsLoaded(tid, loaded));
                });
            }
        }

        // Auto-advance when current track finishes decoding cleanly
        if snap.track_ended_flag {
            self.engine.next_track(
                true,
                self.library.preferences.audio_quality,
                self.library.preferences.autoplay_radio,
            );
        }

        while let Ok(ev) = self.rx.try_recv() {
            match ev {
                BgEvent::HomeLoaded(res, append) => {
                    self.home_loading = false;
                    match res {
                        Ok(feed) => {
                            if append {
                                if let Some(ref mut cur) = self.home_feed {
                                    cur.sections.extend(feed.sections);
                                    cur.continuation = feed.continuation;
                                }
                            } else {
                                self.home_feed = Some(feed);
                            }
                        }
                        Err(e) => self.home_error = Some(e),
                    }
                }
                BgEvent::ExploreLoaded(res) => {
                    self.explore_loading = false;
                    if let Ok(feed) = res { self.explore_feed = Some(feed); }
                }
                BgEvent::ChartsLoaded(res) => {
                    self.charts_loading = false;
                    if let Ok(secs) = res { self.charts_sections = secs; }
                }
                BgEvent::SearchLoaded(res) => {
                    self.search_loading = false;
                    if let Ok(r) = res { self.search_results = Some(r); }
                }
                BgEvent::AlbumLoaded(bid, res) => {
                    if let Some(DetailPage::Album(a, slot, loading)) = self.detail_stack.last_mut() {
                        if a.browse_id == bid {
                            *loading = false;
                            if let Ok(d) = res { *slot = Some(d); }
                        }
                    }
                }
                BgEvent::ArtistLoaded(bid, res) => {
                    if let Some(DetailPage::Artist(a, slot, loading)) = self.detail_stack.last_mut() {
                        if a.browse_id == bid {
                            *loading = false;
                            if let Ok(d) = res { *slot = Some(d); }
                        }
                    }
                }
                BgEvent::PlaylistLoaded(bid, res) => {
                    if let Some(DetailPage::Playlist(p, slot, loading)) = self.detail_stack.last_mut() {
                        if p.browse_id == bid {
                            *loading = false;
                            if let Ok(d) = res { *slot = Some(d); }
                        }
                    }
                }
                BgEvent::MoodLoaded(bid, res) => {
                    if let Some(DetailPage::Mood(m, secs, loading)) = self.detail_stack.last_mut() {
                        if m.browse_id == bid {
                            *loading = false;
                            if let Ok((_, s)) = res { *secs = s; }
                        }
                    }
                }
                BgEvent::LyricsLoaded(tid, loaded) => {
                    if self.last_track_id.as_deref() == Some(&tid) {
                        self.lyrics_loading = false;
                        self.current_lyrics = loaded;
                    }
                }
                BgEvent::YouTubeConnected(res) => match res {
                    Ok((name, handle, avatar, playlists)) => {
                        if let Some(ref mut acct) = self.library.youtube_account {
                            acct.name = name.clone();
                            acct.handle = handle;
                            acct.avatar_url = avatar;
                        }
                        self.synced_yt_playlists = playlists;
                        self.save_library();
                        self.set_toast(format!("Connected YouTube Music: {name}"));
                        self.load_home(None, false);
                    }
                    Err(e) => self.set_toast(format!("YouTube Music auth failed: {e}")),
                },
                BgEvent::SpotifyConnected(res) => match res {
                    Ok(session) => {
                        let name = session.account_name.clone().unwrap_or_else(|| "Spotify".into());
                        self.library.spotify_session = Some(session);
                        self.save_library();
                        self.set_toast(format!("Connected Spotify: {name}"));
                        self.refresh_spotify();
                    }
                    Err(e) => {
                        self.spotify_error = Some(e);
                    }
                },
                BgEvent::SpotifyLibraryLoaded { playlists, liked_count, shelves, error } => {
                    self.spotify_loading = false;
                    self.spotify_playlists = playlists;
                    self.spotify_liked_count = liked_count;
                    self.spotify_home_shelves = shelves;
                    self.spotify_error = error;
                }
                BgEvent::SpotifyPlaylistTracksLoaded(pid, res) => {
                    if let Some(DetailPage::SpotifyPlaylist(p, list, loading)) = self.detail_stack.last_mut() {
                        if p.id == pid {
                            *loading = false;
                            if let Ok(tr) = res { *list = tr; }
                        }
                    }
                }
                BgEvent::SpotifyImportDone(name, tracks) => {
                    self.spotify_importing = None;
                    let count = tracks.len();
                    let ids: Vec<String> = tracks.iter().map(|t| t.id.clone()).collect();
                    for t in tracks { self.library.tracks.insert(t.id.clone(), t); }
                    let pl = LocalPlaylist {
                        id: uuid::Uuid::new_v4().to_string(),
                        name: name.clone(),
                        description: "Imported from Spotify".into(),
                        track_ids: ids,
                        created_epoch: chrono::Utc::now().timestamp(),
                    };
                    self.library.local_playlists.insert(0, pl);
                    self.save_library();
                    self.set_toast(format!("Imported {count} songs into \"{name}\""));
                }
                BgEvent::DownloadFinished(tid, res) => match res {
                    Ok(()) => {
                        self.downloaded_ids.insert(tid);
                        self.set_toast("Offline download complete!");
                    }
                    Err(e) => self.set_toast(format!("Download failed: {e}")),
                },
                BgEvent::LocalScanDone(found) => {
                    for t in &found { self.library.tracks.insert(t.id.clone(), t.clone()); }
                    self.local_tracks = found;
                    self.save_library();
                }
                BgEvent::Toast(m) => self.set_toast(m),
            }
        }
    }
}

// MARK: - eframe::App 120 FPS Render Loop

impl eframe::App for ConvxApp {
    fn update(&mut self, ctx: &Context, _frame: &mut eframe::Frame) {
        if self.applied_font != self.library.preferences.font {
            self.applied_font = self.library.preferences.font;
            install_fonts(ctx, self.applied_font);
        }

        self.artwork.poll_uploads(ctx);
        let snap = self.engine.snapshot();
        self.process_events(&snap);

        // Request smooth animation repaints only while actively playing or loading (zero idle CPU!)
        if snap.is_playing || snap.is_loading || self.show_fullscreen {
            ctx.request_repaint_after(Duration::from_millis(if self.show_fullscreen { 16 } else { 80 }));
        }

        // Global keyboard shortcuts (Space plays/pauses when no text field is focused)
        if !ctx.wants_keyboard_input() {
            ctx.input(|i| {
                if i.key_pressed(Key::Space) {
                    self.engine.toggle_play_pause();
                }
                if i.key_pressed(Key::Escape) && self.show_fullscreen {
                    self.show_fullscreen = false;
                }
                if i.modifiers.command && i.key_pressed(Key::ArrowRight) {
                    self.engine.next_track(false, self.library.preferences.audio_quality, self.library.preferences.autoplay_radio);
                }
                if i.modifiers.command && i.key_pressed(Key::ArrowLeft) {
                    self.engine.prev_track(self.library.preferences.audio_quality, self.library.preferences.autoplay_radio);
                }
            });
        }

        let cur_art_palette = snap
            .current_track
            .as_ref()
            .and_then(|t| t.high_res_artwork())
            .map(|u| self.artwork.palette_for(&u))
            .unwrap_or_default();

        let pal = ConvxPalette::build(
            self.library.preferences.theme,
            self.library.preferences.accent,
            cur_art_palette,
            self.library.preferences.glass_opacity,
        );
        pal.apply(ctx);

        // Full-Screen Apple Music / Convx Mesh Gradient Player Mode
        if self.show_fullscreen {
            egui::CentralPanel::default()
                .frame(Frame::NONE)
                .show(ctx, |ui| {
                    self.render_fullscreen_player(ui, &snap, &pal, cur_art_palette);
                });
            return;
        }

        // Left macOS 26 Music.app Floating Liquid Glass Sidebar
        egui::SidePanel::left("convx_sidebar")
            .exact_width(232.0)
            .resizable(false)
            .frame(Frame::NONE.fill(pal.sidebar_bg).inner_margin(Margin::symmetric(10, 12)))
            .show(ctx, |ui| {
                self.render_sidebar(ui, &pal);
            });

        // Right-Hand Slide-Out macOS Music.app Inspector Drawer (Lyrics & Playing Next)
        if self.show_inspector {
            egui::SidePanel::right("convx_inspector")
                .exact_width(326.0)
                .resizable(false)
                .frame(Frame::NONE.fill(pal.sidebar_bg).inner_margin(Margin::symmetric(12, 12)))
                .show(ctx, |ui| {
                    self.render_inspector(ui, &snap, &pal);
                });
        }

        // Main Content Pane
        egui::CentralPanel::default()
            .frame(Frame::NONE.fill(pal.window_bg))
            .show(ctx, |ui| {
                self.render_main_content(ui, &snap, &pal);
            });

        // Floating macOS 26 Tahoe Liquid Glass Bottom Now Playing Capsule
        self.render_floating_player_bar(ctx, &snap, &pal);

        // Modals & Popups
        self.render_dialogs(ctx, &snap, &pal);
    }
}

// MARK: - Sidebar (macOS 26 Music.app Structure)

impl ConvxApp {
    fn render_sidebar(&mut self, ui: &mut Ui, pal: &ConvxPalette) {
        // Brand wordmark
        ui.horizontal(|ui| {
            ui.add_space(6.0);
            ui.label(
                RichText::new("convx")
                    .font(FontId::new(20.0, FontFamily::Name("wordmark".into())))
                    .color(pal.accent),
            );
            ui.label(
                RichText::new("MUSIC")
                    .font(FontId::proportional(9.5))
                    .strong()
                    .color(pal.text_secondary),
            );
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                ui.label(RichText::new("RUST").size(9.0).strong().color(pal.text_muted));
            });
        });

        ui.add_space(10.0);

        // Inline Glass Search Box
        Frame::NONE
            .fill(if pal.is_dark { Color32::from_rgba_unmultiplied(255, 255, 255, 16) } else { Color32::from_rgba_unmultiplied(0, 0, 0, 12) })
            .corner_radius(CornerRadius::same(9))
            .inner_margin(Margin::symmetric(10, 6))
            .show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.label(RichText::new("🔍").size(12.0).color(pal.text_secondary));
                    let resp = ui.add(
                        TextEdit::singleline(&mut self.search_query)
                            .hint_text("Search")
                            .frame(false)
                            .desired_width(f32::INFINITY),
                    );
                    if resp.lost_focus() && ui.input(|i| i.key_pressed(Key::Enter)) {
                        self.run_search();
                    }
                });
            });

        ui.add_space(12.0);

        let bottom_reserved = 54.0;
        ScrollArea::vertical()
            .max_height((ui.available_height() - bottom_reserved).max(120.0))
            .show(ui, |ui| {
                self.sidebar_section_label(ui, "DISCOVER", pal);
                self.sidebar_item(ui, "⌂", "Home", NavTab::Home, pal.accent, pal);
                self.sidebar_item(ui, "⊞", "New", NavTab::Explore, pal.accent, pal);
                self.sidebar_item(ui, "↗", "Charts", NavTab::Charts, pal.accent, pal);
                self.sidebar_item(ui, "◉", "Radio", NavTab::Radio, pal.accent, pal);
                let sp_label = if self.library.spotify_session.is_some() { "Spotify  ●" } else { "Spotify" };
                self.sidebar_item(ui, "♫", sp_label, NavTab::Spotify, pal.spotify_green, pal);

                ui.add_space(12.0);
                self.sidebar_section_label(ui, "LIBRARY", pal);
                self.sidebar_item(ui, "◷", "Recently Added", NavTab::RecentlyAdded, pal.accent, pal);
                self.sidebar_item(ui, "♪", "Artists", NavTab::Artists, pal.accent, pal);
                self.sidebar_item(ui, "❏", "Albums", NavTab::Albums, pal.accent, pal);
                self.sidebar_item(ui, "♬", "Songs", NavTab::Songs, pal.accent, pal);
                self.sidebar_item(ui, "♥", "Favorites", NavTab::Favorites, pal.accent, pal);
                self.sidebar_item(ui, "↓", "Downloaded", NavTab::Downloaded, pal.accent, pal);
                self.sidebar_item(ui, "▤", "Local Music", NavTab::LocalMusic, pal.accent, pal);
                self.sidebar_item(ui, "↺", "History & Stats", NavTab::History, pal.accent, pal);

                ui.add_space(12.0);
                ui.horizontal(|ui| {
                    self.sidebar_section_label(ui, "PLAYLISTS", pal);
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui.small_button("+").on_hover_text("New Playlist").clicked() {
                            self.new_playlist_name.clear();
                            self.show_new_playlist_dialog = true;
                        }
                    });
                });

                let pls = self.library.local_playlists.clone();
                for pl in pls {
                    self.sidebar_item(ui, "≡", &pl.name, NavTab::LocalPlaylist(pl.id), pal.accent, pal);
                }
                let yt_pls = self.synced_yt_playlists.clone();
                for pl in yt_pls {
                    let pl_title = pl.title.clone();
                    self.sidebar_item(ui, "☁", &pl_title, NavTab::RemotePlaylist(pl), pal.accent, pal);
                }
            });

        // Bottom Account & Settings Footer
        ui.with_layout(Layout::bottom_up(Align::LEFT), |ui| {
            ui.horizontal(|ui| {
                let acct_label = self
                    .library
                    .youtube_account
                    .as_ref()
                    .map(|a| a.name.clone())
                    .unwrap_or_else(|| "Sign In (YT Music)".into());
                if ui
                    .add(egui::Button::new(RichText::new(format!("👤  {acct_label}")).size(12.0)).frame(false))
                    .clicked()
                {
                    self.show_yt_dialog = true;
                }
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    if ui
                        .add(egui::Button::new(RichText::new("⚙").size(15.0).color(pal.text_secondary)).frame(false))
                        .on_hover_text("Settings")
                        .clicked()
                    {
                        self.tab = NavTab::Settings;
                        self.detail_stack.clear();
                    }
                });
            });
            ui.separator();
        });
    }

    fn sidebar_section_label(&self, ui: &mut Ui, text: &str, pal: &ConvxPalette) {
        ui.label(RichText::new(text).size(10.0).strong().color(pal.text_muted));
        ui.add_space(3.0);
    }

    fn sidebar_item(&mut self, ui: &mut Ui, icon: &str, label: &str, target: NavTab, icon_col: Color32, pal: &ConvxPalette) {
        let selected = self.tab == target && self.detail_stack.is_empty();
        let (rect, resp) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 30.0), Sense::click());
        let bg = if selected {
            pal.accent.gamma_multiply(0.22)
        } else if resp.hovered() {
            pal.surface_hover
        } else {
            Color32::TRANSPARENT
        };
        ui.painter().rect_filled(rect, CornerRadius::same(8), bg);
        ui.painter().text(
            Pos2::new(rect.left() + 10.0, rect.center().y),
            egui::Align2::LEFT_CENTER,
            icon,
            FontId::proportional(14.0),
            if selected { pal.accent } else { icon_col },
        );
        ui.painter().text(
            Pos2::new(rect.left() + 32.0, rect.center().y),
            egui::Align2::LEFT_CENTER,
            label,
            FontId::proportional(13.0),
            if selected { pal.text_primary } else { pal.text_primary.gamma_multiply(0.92) },
        );
        if resp.clicked() {
            self.tab = target.clone();
            self.detail_stack.clear();
            match target {
                NavTab::Explore if self.explore_feed.is_none() => self.load_explore(),
                NavTab::Charts if self.charts_sections.is_empty() => self.load_charts(),
                NavTab::RemotePlaylist(p) => self.open_playlist(p),
                _ => {}
            }
        }
    }
}

// MARK: - Main Content Router & Pages

impl ConvxApp {
    fn render_main_content(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        // Top Back Navigation Strip when inside a Detail Page
        if !self.detail_stack.is_empty() {
            Frame::NONE.inner_margin(Margin { left: 24, right: 24, top: 12, bottom: 4 }).show(ui, |ui| {
                if ui.button(RichText::new("← Back").size(13.0).strong()).clicked() {
                    self.detail_stack.pop();
                }
            });
        }

        ScrollArea::vertical()
            .id_salt("main_scroll")
            .auto_shrink([false, false])
            .show(ui, |ui| {
                Frame::NONE
                    .inner_margin(Margin { left: 28, right: 28, top: 14, bottom: 112 })
                    .show(ui, |ui| {
                        if let Some(detail) = self.detail_stack.last().cloned() {
                            self.render_detail_page(ui, detail, snap, pal);
                        } else {
                            match self.tab.clone() {
                                NavTab::Home => self.render_home(ui, snap, pal),
                                NavTab::Explore => self.render_explore(ui, snap, pal),
                                NavTab::Charts => self.render_charts(ui, snap, pal),
                                NavTab::Radio => self.render_radio(ui, pal),
                                NavTab::Spotify => self.render_spotify_hub(ui, pal),
                                NavTab::Search => self.render_search(ui, snap, pal),
                                NavTab::RecentlyAdded => {
                                    let mut tracks: Vec<Track> = self.library.tracks.values().cloned().collect();
                                    tracks.sort_by(|a, b| b.added_epoch_secs.cmp(&a.added_epoch_secs));
                                    self.render_library_tracks(ui, "Recently Added", "Your latest tracks", &tracks, snap, pal);
                                }
                                NavTab::Artists => self.render_library_artists(ui, pal),
                                NavTab::Albums => self.render_library_albums(ui, pal),
                                NavTab::Songs => {
                                    let mut tracks: Vec<Track> = self.library.tracks.values().cloned().collect();
                                    tracks.sort_by(|a, b| a.title.to_lowercase().cmp(&b.title.to_lowercase()));
                                    self.render_library_tracks(ui, "Songs", "All songs in your library", &tracks, snap, pal);
                                }
                                NavTab::Favorites => {
                                    let tracks: Vec<Track> = self.library.liked_track_ids.iter().filter_map(|id| self.library.tracks.get(id).cloned()).collect();
                                    self.render_library_tracks(ui, "Favorites", "Your liked tracks", &tracks, snap, pal);
                                }
                                NavTab::Downloaded => {
                                    let tracks: Vec<Track> = self.downloaded_ids.iter().filter_map(|id| self.library.tracks.get(id).cloned()).collect();
                                    self.render_library_tracks(ui, "Downloaded", "Ad-free offline M4A audio", &tracks, snap, pal);
                                }
                                NavTab::LocalMusic => self.render_local_music(ui, snap, pal),
                                NavTab::History => self.render_history(ui, snap, pal),
                                NavTab::LocalPlaylist(id) => self.render_local_playlist(ui, &id, snap, pal),
                                NavTab::RemotePlaylist(_) => {}
                                NavTab::Settings => self.render_settings(ui, pal),
                            }
                        }
                    });
            });
    }

    fn render_home(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        ui.horizontal(|ui| {
            ui.label(RichText::new("Home").size(32.0).strong());
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if ui.button("↻ Refresh").clicked() {
                    self.selected_chip = None;
                    self.load_home(None, false);
                }
            });
        });
        ui.add_space(10.0);

        // Mood Filter Chips
        if let Some(chips) = self.home_feed.as_ref().map(|f| f.chips.clone()) {
            if !chips.is_empty() {
                ScrollArea::horizontal().id_salt("home_chips").show(ui, |ui| {
                    ui.horizontal(|ui| {
                        let all_sel = self.selected_chip.is_none();
                        if self.pill_button(ui, "All", all_sel, pal) {
                            self.selected_chip = None;
                            self.load_home(None, false);
                        }
                        for chip in chips {
                            let is_sel = self.selected_chip.as_deref() == Some(&chip.title) || chip.is_selected;
                            if self.pill_button(ui, &chip.title, is_sel, pal) {
                                if is_sel {
                                    self.selected_chip = None;
                                    self.load_home(None, false);
                                } else {
                                    self.selected_chip = Some(chip.title.clone());
                                    self.load_home(chip.params.clone(), false);
                                }
                            }
                        }
                    });
                });
                ui.add_space(16.0);
            }
        }

        // Listen Again shelf from real history
        let mut recent_tracks = Vec::new();
        let mut seen = HashSet::new();
        for h in &self.library.history {
            if seen.insert(h.track_id.clone()) {
                if let Some(t) = self.library.tracks.get(&h.track_id) {
                    recent_tracks.push(BrowseCardItem::Song(t.clone()));
                    if recent_tracks.len() >= 14 { break; }
                }
            }
        }
        if !recent_tracks.is_empty() && self.selected_chip.is_none() {
            self.render_horizontal_shelf(ui, "Listen Again", Some("CONVX"), &recent_tracks, 152.0, pal);
            ui.add_space(20.0);
        }

        if self.home_loading && self.home_feed.is_none() {
            ui.horizontal(|ui| { ui.spinner(); ui.label("Loading YouTube Music..."); });
            return;
        }
        if let Some(ref err) = self.home_error {
            if self.home_feed.is_none() {
                ui.colored_label(Color32::from_rgb(255, 110, 90), format!("Could not load feed: {err}"));
                if ui.button("Retry").clicked() { self.load_home(None, false); }
                return;
            }
        }

        if let Some(feed) = self.home_feed.clone() {
            for (idx, sec) in feed.sections.iter().enumerate() {
                if idx == 0 && !sec.is_quick_picks {
                    // Convx Top Picks Hero Carousel!
                    ui.label(RichText::new("MADE FOR YOU").size(10.5).strong().color(pal.text_muted));
                    ui.label(RichText::new(if sec.title.is_empty() { "Top Picks for You" } else { &sec.title }).size(21.0).strong());
                    ui.add_space(8.0);
                    ScrollArea::horizontal().id_salt("hero_rail").show(ui, |ui| {
                        ui.horizontal(|ui| {
                            ui.spacing_mut().item_spacing.x = 16.0;
                            for item in &sec.items {
                                self.render_hero_card(ui, item, pal);
                            }
                        });
                    });
                } else if sec.is_quick_picks {
                    self.render_quick_picks(ui, sec, snap, pal);
                } else {
                    self.render_horizontal_shelf(ui, &sec.title, sec.strapline.as_deref(), &sec.items, 162.0, pal);
                }
                ui.add_space(22.0);
            }

            if feed.continuation.is_some() {
                ui.horizontal(|ui| {
                    if self.home_loading {
                        ui.spinner();
                    } else if ui.button("Load More Recommendations").clicked() {
                        self.load_home(None, true);
                    }
                });
            }
        }
    }

    fn render_explore(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        ui.horizontal(|ui| {
            ui.label(RichText::new("New").size(32.0).strong());
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if ui.button("↻ Refresh").clicked() { self.load_explore(); }
            });
        });
        ui.add_space(14.0);

        if self.explore_loading && self.explore_feed.is_none() {
            ui.horizontal(|ui| { ui.spinner(); ui.label("Loading New Releases & Moods..."); });
            return;
        }
        if let Some(feed) = self.explore_feed.clone() {
            for sec in &feed.sections {
                if sec.is_quick_picks {
                    self.render_quick_picks(ui, sec, snap, pal);
                } else {
                    self.render_horizontal_shelf(ui, &sec.title, sec.strapline.as_deref(), &sec.items, 162.0, pal);
                }
                ui.add_space(22.0);
            }

            if !feed.moods.is_empty() {
                ui.label(RichText::new("BROWSE BY VIBE").size(10.5).strong().color(pal.text_muted));
                ui.label(RichText::new("Moods & Genres").size(21.0).strong());
                ui.add_space(10.0);
                let cols = ((ui.available_width() / 182.0) as usize).max(2);
                egui::Grid::new("moods_grid").spacing(Vec2::new(10.0, 10.0)).show(ui, |ui| {
                    for (i, mood) in feed.moods.iter().enumerate() {
                        let c = Color32::from_rgb(mood.stripe_rgb[0], mood.stripe_rgb[1], mood.stripe_rgb[2]);
                        let (rect, resp) = ui.allocate_exact_size(Vec2::new(172.0, 42.0), Sense::click());
                        ui.painter().rect_filled(
                            rect,
                            CornerRadius::same(10),
                            Color32::from_rgba_unmultiplied(c.r(), c.g(), c.b(), if resp.hovered() { 64 } else { 32 }),
                        );
                        ui.painter().rect_filled(
                            Rect::from_min_size(Pos2::new(rect.left() + 8.0, rect.top() + 9.0), Vec2::new(4.0, 24.0)),
                            CornerRadius::same(2),
                            c,
                        );
                        ui.painter().text(
                            Pos2::new(rect.left() + 20.0, rect.center().y),
                            egui::Align2::LEFT_CENTER,
                            &mood.title,
                            FontId::proportional(13.0),
                            pal.text_primary,
                        );
                        if resp.clicked() { self.open_mood(mood.clone()); }
                        if (i + 1) % cols == 0 { ui.end_row(); }
                    }
                });
            }
        }
    }

    fn render_charts(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        ui.horizontal(|ui| {
            ui.label(RichText::new("Charts").size(32.0).strong());
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if ui.button("↻ Refresh").clicked() { self.load_charts(); }
            });
        });
        ui.add_space(14.0);
        if self.charts_loading && self.charts_sections.is_empty() {
            ui.horizontal(|ui| { ui.spinner(); ui.label("Loading Charts..."); });
            return;
        }
        for sec in self.charts_sections.clone() {
            if sec.is_quick_picks {
                self.render_quick_picks(ui, &sec, snap, pal);
            } else {
                self.render_horizontal_shelf(ui, &sec.title, sec.strapline.as_deref(), &sec.items, 162.0, pal);
            }
            ui.add_space(22.0);
        }
    }

    fn render_radio(&mut self, ui: &mut Ui, pal: &ConvxPalette) {
        ui.label(RichText::new("Radio").size(32.0).strong());
        ui.label(RichText::new("Instant ad-free endless mixes powered by YouTube Music").color(pal.text_secondary));
        ui.add_space(16.0);

        const STATIONS: &[(&str, &str, &str, [u8; 3])] = &[
            ("Convx Chill", "Lo-Fi, Ambient & Smooth Beats", "chill lofi beats ambient music", [92, 102, 224]),
            ("Top Pop Hits", "Biggest Chart Toppers Right Now", "top pop hits 2026", [250, 45, 72]),
            ("Late Night Drive", "Synthwave, R&B & Midnight Vibes", "late night drive synthwave r&b", [40, 148, 220]),
            ("Deep Focus", "Instrumental Piano & Study Flow", "deep focus study instrumental piano", [36, 186, 146]),
            ("Workout Energy", "High-BPM Electronic & Hip-Hop", "workout gym hype electronic hip hop", [236, 98, 52]),
            ("Indie & Dream Pop", "Fresh Alternative & Indie", "indie alternative dream pop", [176, 86, 214]),
        ];

        egui::Grid::new("radio_grid").spacing(Vec2::new(16.0, 16.0)).show(ui, |ui| {
            for (i, (title, sub, query, rgb)) in STATIONS.iter().enumerate() {
                let c = Color32::from_rgb(rgb[0], rgb[1], rgb[2]);
                let (rect, resp) = ui.allocate_exact_size(Vec2::new(260.0, 124.0), Sense::click());
                ui.painter().rect_filled(rect, CornerRadius::same(16), if resp.hovered() { c } else { c.gamma_multiply(0.86) });
                ui.painter().text(Pos2::new(rect.left() + 16.0, rect.top() + 24.0), egui::Align2::LEFT_CENTER, "LIVE MIX", FontId::proportional(10.0), Color32::from_white_alpha(200));
                ui.painter().text(Pos2::new(rect.left() + 16.0, rect.top() + 56.0), egui::Align2::LEFT_CENTER, *title, FontId::proportional(20.0), Color32::WHITE);
                ui.painter().text(Pos2::new(rect.left() + 16.0, rect.top() + 84.0), egui::Align2::LEFT_CENTER, *sub, FontId::proportional(12.0), Color32::from_white_alpha(220));
                ui.painter().text(Pos2::new(rect.right() - 28.0, rect.top() + 28.0), egui::Align2::CENTER_CENTER, "▶", FontId::proportional(20.0), Color32::WHITE);
                if resp.clicked() {
                    let yt = self.yt.clone();
                    let eng = self.engine.clone();
                    let q = (*query).to_string();
                    let qual = self.library.preferences.audio_quality;
                    let tx = self.tx.clone();
                    let st_name = (*title).to_string();
                    self.set_toast(format!("Starting {st_name} Radio..."));
                    self.rt.spawn(async move {
                        if let Ok(res) = yt.search(&q, SearchScope::Songs).await {
                            let songs: Vec<Track> = res.sections.into_iter().flat_map(|s| s.items).filter_map(|it| match it { BrowseCardItem::Song(t) => Some(t), _ => None }).collect();
                            if !songs.is_empty() {
                                eng.play_queue(songs, 0, true, qual, true);
                                let _ = tx.send(BgEvent::Toast(format!("Playing {st_name} Radio")));
                            }
                        }
                    });
                }
                if (i + 1) % 3 == 0 { ui.end_row(); }
            }
        });
    }

    fn render_spotify_hub(&mut self, ui: &mut Ui, pal: &ConvxPalette) {
        ui.horizontal(|ui| {
            ui.label(RichText::new("Spotify").size(32.0).strong());
            ui.label(RichText::new("  FREE & PREMIUM").size(11.0).strong().color(pal.spotify_green));
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if self.library.spotify_session.is_some() {
                    if ui.button("Disconnect").clicked() {
                        self.library.spotify_session = None;
                        self.spotify_playlists.clear();
                        self.spotify_home_shelves.clear();
                        self.spotify_liked_count = 0;
                        self.save_library();
                        let sc = self.spotify_client.clone();
                        self.rt.spawn(async move { sc.configure(None).await; });
                        self.set_toast("Disconnected Spotify");
                    }
                    if ui.button("↻ Refresh").clicked() { self.refresh_spotify(); }
                }
            });
        });
        ui.label(RichText::new("Connect any non-premium (Free) or Premium Spotify account — browse playlists & Liked Songs, import to library, and play ad-free.").color(pal.text_secondary));
        ui.add_space(16.0);

        if let Some(ref importing) = self.spotify_importing {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label(RichText::new(format!("Importing \"{importing}\" from Spotify...")).color(pal.spotify_green));
            });
            ui.add_space(10.0);
        }

        if let Some(ref err) = self.spotify_error {
            ui.colored_label(Color32::from_rgb(255, 130, 90), err);
            ui.add_space(8.0);
        }

        if self.library.spotify_session.is_none() {
            Frame::NONE
                .fill(pal.surface)
                .corner_radius(CornerRadius::same(16))
                .stroke(Stroke::new(1.0_f32, pal.glass_stroke))
                .inner_margin(Margin::same(28))
                .show(ui, |ui| {
                    ui.vertical_centered(|ui| {
                        ui.label(RichText::new("Connect Your Free or Premium Spotify Account").size(20.0).strong());
                        ui.add_space(8.0);
                        ui.label(RichText::new("No Spotify Premium or API key required. Import your playlists and stream every track ad-free via Convx.").color(pal.text_secondary));
                        ui.add_space(14.0);
                        if ui.add(egui::Button::new(RichText::new("  Connect Spotify Account  ").size(14.0).strong().color(Color32::WHITE)).fill(pal.spotify_green).corner_radius(CornerRadius::same(18))).clicked() {
                            self.show_spotify_dialog = true;
                        }
                    });
                });
            return;
        }

        // Connected Header + Liked Songs Card
        let acct_name = self.library.spotify_session.as_ref().and_then(|s| s.account_name.clone()).unwrap_or_else(|| "Spotify User".into());
        ui.horizontal(|ui| {
            Frame::NONE.fill(pal.surface).corner_radius(CornerRadius::same(14)).inner_margin(Margin::same(14)).show(ui, |ui| {
                ui.vertical(|ui| {
                    ui.label(RichText::new(&acct_name).size(16.0).strong());
                    ui.label(RichText::new("Connected • Ad-Free Playback Ready").size(12.0).color(pal.spotify_green));
                });
            });
            ui.add_space(12.0);
            let liked_pl = SpotifyPlaylist {
                id: "__LIKED_SONGS__".into(),
                name: "Spotify Liked Songs".into(),
                owner_name: Some(acct_name),
                track_count: Some(self.spotify_liked_count),
                artwork_url: None,
                is_liked_songs: true,
            };
            Frame::NONE.fill(pal.surface).corner_radius(CornerRadius::same(14)).inner_margin(Margin::same(14)).show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.vertical(|ui| {
                        ui.label(RichText::new("♥  Spotify Liked Songs").size(15.0).strong());
                        ui.label(RichText::new(format!("{} songs", self.spotify_liked_count)).size(12.0).color(pal.text_secondary));
                    });
                    ui.add_space(14.0);
                    if ui.button("Open").clicked() { self.open_spotify_playlist(liked_pl.clone()); }
                    if ui.button("Import").clicked() { self.start_spotify_import(liked_pl); }
                });
            });
        });
        ui.add_space(20.0);

        if self.spotify_loading && self.spotify_playlists.is_empty() {
            ui.horizontal(|ui| { ui.spinner(); ui.label("Loading your Spotify playlists..."); });
            return;
        }

        if !self.spotify_playlists.is_empty() {
            ui.label(RichText::new("Your Spotify Playlists").size(20.0).strong());
            ui.add_space(10.0);
            let cols = ((ui.available_width() / 178.0) as usize).max(2);
            let pls = self.spotify_playlists.clone();
            egui::Grid::new("sp_pl_grid").spacing(Vec2::new(16.0, 18.0)).show(ui, |ui| {
                for (i, pl) in pls.iter().enumerate() {
                    ui.vertical(|ui| {
                        let resp = self.render_artwork_box(ui, pl.artwork_url.as_deref(), 158.0, false, pal);
                        ui.add_space(5.0);
                        ui.add(egui::Label::new(RichText::new(&pl.name).size(13.0).strong()).truncate());
                        let sub = pl.track_count.map(|c| format!("{c} songs")).unwrap_or_else(|| "Playlist".into());
                        ui.horizontal(|ui| {
                            ui.label(RichText::new(sub).size(11.5).color(pal.text_secondary));
                            if ui.small_button("Import").clicked() { self.start_spotify_import(pl.clone()); }
                        });
                        if resp.clicked() { self.open_spotify_playlist(pl.clone()); }
                    });
                    if (i + 1) % cols == 0 { ui.end_row(); }
                }
            });
            ui.add_space(22.0);
        }

        for shelf in self.spotify_home_shelves.clone() {
            ui.label(RichText::new("SPOTIFY FOR YOU").size(10.0).strong().color(pal.spotify_green));
            ui.label(RichText::new(&shelf.title).size(20.0).strong());
            ui.add_space(8.0);
            ScrollArea::horizontal().id_salt(format!("sp_shelf_{}", shelf.title)).show(ui, |ui| {
                ui.horizontal(|ui| {
                    ui.spacing_mut().item_spacing.x = 14.0;
                    for item in &shelf.items {
                        ui.vertical(|ui| {
                            ui.set_width(154.0);
                            let resp = self.render_artwork_box(ui, item.artwork_url.as_deref(), 154.0, item.kind == "artist", pal);
                            ui.add_space(4.0);
                            ui.add(egui::Label::new(RichText::new(&item.title).size(13.0).strong()).truncate());
                            if resp.clicked() {
                                if item.kind == "playlist" {
                                    self.open_spotify_playlist(SpotifyPlaylist {
                                        id: item.spotify_id().to_string(),
                                        name: item.title.clone(),
                                        owner_name: None,
                                        track_count: None,
                                        artwork_url: item.artwork_url.clone(),
                                        is_liked_songs: false,
                                    });
                                } else {
                                    self.search_query = item.title.clone();
                                    self.run_search();
                                }
                            }
                        });
                    }
                });
            });
            ui.add_space(18.0);
        }
    }

    fn render_search(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        let heading = if self.search_query.is_empty() {
            "Search".to_string()
        } else {
            format!("Results for \"{}\"", self.search_query)
        };
        ui.label(RichText::new(heading).size(30.0).strong());
        ui.add_space(8.0);

        ui.horizontal(|ui| {
            for &scope in SearchScope::ALL {
                if self.pill_button(ui, scope.label(), self.search_scope == scope, pal) {
                    self.search_scope = scope;
                    if !self.search_query.is_empty() { self.run_search(); }
                }
            }
        });
        ui.add_space(16.0);

        if self.search_loading {
            ui.horizontal(|ui| { ui.spinner(); ui.label("Searching YouTube Music..."); });
            return;
        }

        if let Some(res) = self.search_results.clone() {
            if let Some(top) = res.top_result {
                ui.label(RichText::new("Top Result").size(19.0).strong());
                ui.add_space(8.0);
                Frame::NONE
                    .fill(pal.surface)
                    .corner_radius(CornerRadius::same(14))
                    .stroke(Stroke::new(1.0_f32, pal.glass_stroke))
                    .inner_margin(Margin::same(14))
                    .show(ui, |ui| {
                        ui.horizontal(|ui| {
                            let art_resp = self.render_artwork_box(ui, top.artwork_url().as_deref(), 92.0, top.is_circular(), pal);
                            ui.add_space(12.0);
                            ui.vertical(|ui| {
                                ui.label(RichText::new(top.title()).size(20.0).strong());
                                ui.label(RichText::new(top.subtitle()).size(13.0).color(pal.text_secondary));
                                ui.add_space(8.0);
                                if ui.add(egui::Button::new(RichText::new("  ▶ Play  ").color(Color32::WHITE).strong()).fill(pal.accent).corner_radius(CornerRadius::same(14))).clicked() || art_resp.clicked() {
                                    self.open_card(top.clone());
                                }
                            });
                        });
                    });
                ui.add_space(18.0);
            }

            for sec in &res.sections {
                let songs: Vec<Track> = sec.items.iter().filter_map(|i| match i { BrowseCardItem::Song(t) => Some(t.clone()), _ => None }).collect();
                if !songs.is_empty() && songs.len() == sec.items.len() {
                    ui.label(RichText::new(&sec.title).size(19.0).strong());
                    ui.add_space(6.0);
                    for (idx, t) in songs.iter().enumerate() {
                        self.render_track_row(ui, t, None, true, idx % 2 == 1, &songs, snap, pal);
                    }
                } else {
                    self.render_horizontal_shelf(ui, &sec.title, None, &sec.items, 160.0, pal);
                }
                ui.add_space(18.0);
            }
        } else if !self.library.recent_searches.is_empty() {
            ui.label(RichText::new("Recent Searches").size(18.0).strong());
            ui.add_space(8.0);
            for recent in self.library.recent_searches.clone() {
                if ui.add(egui::Button::new(format!("↺  {recent}")).frame(false)).clicked() {
                    self.search_query = recent;
                    self.run_search();
                }
            }
        } else {
            ui.label(RichText::new("Type in the sidebar Search box and press Enter to find any song, album, artist, or playlist ad-free.").color(pal.text_secondary));
        }
    }

    fn render_detail_page(&mut self, ui: &mut Ui, detail: DetailPage, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        match detail {
            DetailPage::Album(album, opt_detail, loading) => {
                let title = opt_detail.as_ref().map(|d| d.album.title.clone()).unwrap_or_else(|| album.title.clone());
                let art_url = opt_detail.as_ref().and_then(|d| d.album.artwork()).or_else(|| album.artwork());
                let artist_txt = opt_detail.as_ref().map(|d| d.album.artist_display()).unwrap_or_else(|| album.artist_display());
                let sub = opt_detail.as_ref().map(|d| d.subtitle.clone()).unwrap_or_else(|| "Album".into());

                ui.horizontal(|ui| {
                    let _ = self.render_artwork_box(ui, art_url.as_deref(), 200.0, false, pal);
                    ui.add_space(20.0);
                    ui.vertical(|ui| {
                        ui.label(RichText::new(&title).size(26.0).strong());
                        ui.label(RichText::new(&artist_txt).size(18.0).color(pal.accent));
                        ui.label(RichText::new(&sub).size(12.5).color(pal.text_secondary));
                        ui.add_space(16.0);
                        ui.horizontal(|ui| {
                            if let Some(ref d) = opt_detail {
                                if ui.add(egui::Button::new(RichText::new("  ▶ Play  ").color(Color32::WHITE).strong()).fill(pal.accent).corner_radius(CornerRadius::same(8))).clicked() {
                                    self.play_list(d.tracks.clone(), 0, false);
                                }
                                if ui.button("  🔀 Shuffle  ").clicked() {
                                    self.play_list(d.tracks.clone(), 0, true);
                                }
                                let saved = self.library.saved_albums.iter().any(|a| a.browse_id == album.browse_id);
                                if ui.button(if saved { "✓ In Library" } else { "+ Add Album" }).clicked() {
                                    if saved {
                                        self.library.saved_albums.retain(|a| a.browse_id != album.browse_id);
                                    } else {
                                        self.library.saved_albums.insert(0, d.album.clone());
                                    }
                                    self.save_library();
                                }
                                if ui.button("↓ Download All").clicked() {
                                    for t in d.tracks.clone() { self.trigger_download(t); }
                                }
                            }
                        });
                    });
                });
                ui.add_space(18.0);
                ui.separator();
                ui.add_space(8.0);

                if loading {
                    ui.horizontal(|ui| { ui.spinner(); ui.label("Loading tracks..."); });
                } else if let Some(d) = opt_detail {
                    for (idx, t) in d.tracks.iter().enumerate() {
                        self.render_track_row(ui, t, Some(idx + 1), false, idx % 2 == 1, &d.tracks, snap, pal);
                    }
                    for rel in &d.related {
                        ui.add_space(20.0);
                        self.render_horizontal_shelf(ui, &rel.title, None, &rel.items, 156.0, pal);
                    }
                }
            }
            DetailPage::Playlist(pl, opt_detail, loading) => {
                let title = opt_detail.as_ref().map(|d| d.playlist.title.clone()).unwrap_or_else(|| pl.title.clone());
                let art_url = opt_detail.as_ref().and_then(|d| d.playlist.artwork()).or_else(|| pl.artwork());
                ui.horizontal(|ui| {
                    let _ = self.render_artwork_box(ui, art_url.as_deref(), 196.0, false, pal);
                    ui.add_space(20.0);
                    ui.vertical(|ui| {
                        ui.label(RichText::new("PLAYLIST").size(10.5).strong().color(pal.text_muted));
                        ui.label(RichText::new(&title).size(26.0).strong());
                        if let Some(ref d) = opt_detail {
                            ui.label(RichText::new(&d.subtitle).size(13.0).color(pal.text_secondary));
                            ui.add_space(14.0);
                            ui.horizontal(|ui| {
                                if ui.add(egui::Button::new(RichText::new("  ▶ Play  ").color(Color32::WHITE).strong()).fill(pal.accent).corner_radius(CornerRadius::same(8))).clicked() {
                                    self.play_list(d.tracks.clone(), 0, false);
                                }
                                if ui.button("  🔀 Shuffle  ").clicked() {
                                    self.play_list(d.tracks.clone(), 0, true);
                                }
                            });
                        }
                    });
                });
                ui.add_space(16.0);
                ui.separator();
                if loading {
                    ui.horizontal(|ui| { ui.spinner(); ui.label("Loading playlist..."); });
                } else if let Some(d) = opt_detail {
                    for (idx, t) in d.tracks.iter().enumerate() {
                        self.render_track_row(ui, t, None, true, idx % 2 == 1, &d.tracks, snap, pal);
                    }
                }
            }
            DetailPage::Artist(artist, opt_detail, loading) => {
                let name = opt_detail.as_ref().map(|d| d.artist.name.clone()).unwrap_or_else(|| artist.name.clone());
                let art_url = opt_detail.as_ref().and_then(|d| d.banner_url.clone()).or_else(|| artist.artwork());
                ui.horizontal(|ui| {
                    let _ = self.render_artwork_box(ui, art_url.as_deref(), 164.0, true, pal);
                    ui.add_space(20.0);
                    ui.vertical(|ui| {
                        ui.label(RichText::new(&name).size(32.0).strong());
                        if let Some(ref d) = opt_detail {
                            if let Some(ref s) = d.subscriber_count {
                                ui.label(RichText::new(s).size(13.0).color(pal.text_secondary));
                            }
                            ui.add_space(12.0);
                            ui.horizontal(|ui| {
                                if ui.add(egui::Button::new(RichText::new("  ▶ Play Top Songs  ").color(Color32::WHITE).strong()).fill(pal.accent).corner_radius(CornerRadius::same(16))).clicked() {
                                    self.play_list(d.top_songs.clone(), 0, false);
                                }
                                let saved = self.library.saved_artists.iter().any(|a| a.browse_id == artist.browse_id);
                                if ui.button(if saved { "★ Favorited" } else { "☆ Favorite Artist" }).clicked() {
                                    if saved {
                                        self.library.saved_artists.retain(|a| a.browse_id != artist.browse_id);
                                    } else {
                                        self.library.saved_artists.insert(0, d.artist.clone());
                                    }
                                    self.save_library();
                                }
                            });
                        }
                    });
                });
                ui.add_space(18.0);
                if loading {
                    ui.horizontal(|ui| { ui.spinner(); ui.label("Loading artist..."); });
                } else if let Some(d) = opt_detail {
                    if !d.top_songs.is_empty() {
                        ui.label(RichText::new("Top Songs").size(20.0).strong());
                        ui.add_space(6.0);
                        for (idx, t) in d.top_songs.iter().enumerate() {
                            self.render_track_row(ui, t, None, true, idx % 2 == 1, &d.top_songs, snap, pal);
                        }
                    }
                    for sec in &d.sections {
                        ui.add_space(20.0);
                        self.render_horizontal_shelf(ui, &sec.title, None, &sec.items, 160.0, pal);
                    }
                }
            }
            DetailPage::Mood(mood, sections, loading) => {
                ui.label(RichText::new(&mood.title).size(30.0).strong());
                ui.add_space(14.0);
                if loading {
                    ui.horizontal(|ui| { ui.spinner(); ui.label("Loading category..."); });
                } else {
                    for sec in &sections {
                        self.render_horizontal_shelf(ui, &sec.title, None, &sec.items, 160.0, pal);
                        ui.add_space(20.0);
                    }
                }
            }
            DetailPage::SpotifyPlaylist(pl, tracks, loading) => {
                ui.horizontal(|ui| {
                    let _ = self.render_artwork_box(ui, pl.artwork_url.as_deref(), 184.0, false, pal);
                    ui.add_space(20.0);
                    ui.vertical(|ui| {
                        ui.label(RichText::new("SPOTIFY • AD-FREE PLAYBACK").size(10.5).strong().color(pal.spotify_green));
                        ui.label(RichText::new(&pl.name).size(26.0).strong());
                        ui.label(RichText::new(format!("{} tracks", tracks.len())).size(13.0).color(pal.text_secondary));
                        ui.add_space(14.0);
                        ui.horizontal(|ui| {
                            if !tracks.is_empty() {
                                if ui.add(egui::Button::new(RichText::new("  ▶ Play Ad-Free  ").color(Color32::WHITE).strong()).fill(pal.accent).corner_radius(CornerRadius::same(8))).clicked() {
                                    self.play_spotify_track(tracks[0].clone(), tracks[1..].to_vec());
                                }
                                if ui.button("Import to Library").clicked() {
                                    self.start_spotify_import(pl.clone());
                                }
                            }
                        });
                    });
                });
                ui.add_space(16.0);
                ui.separator();
                if loading {
                    ui.horizontal(|ui| { ui.spinner(); ui.label("Loading Spotify tracks..."); });
                } else {
                    for (idx, spt) in tracks.iter().enumerate() {
                        let (rect, resp) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 46.0), Sense::click());
                        let bg = if resp.hovered() { pal.surface_hover } else if idx % 2 == 1 { Color32::from_rgba_unmultiplied(128, 128, 128, 10) } else { Color32::TRANSPARENT };
                        ui.painter().rect_filled(rect, CornerRadius::same(8), bg);
                        ui.painter().text(Pos2::new(rect.left() + 14.0, rect.center().y), egui::Align2::LEFT_CENTER, format!("{}", idx + 1), FontId::proportional(12.0), pal.text_muted);
                        ui.painter().text(Pos2::new(rect.left() + 44.0, rect.top() + 14.0), egui::Align2::LEFT_CENTER, &spt.title, FontId::proportional(13.5), pal.text_primary);
                        ui.painter().text(Pos2::new(rect.left() + 44.0, rect.top() + 31.0), egui::Align2::LEFT_CENTER, spt.artist_display(), FontId::proportional(11.5), pal.text_secondary);
                        ui.painter().text(Pos2::new(rect.right() - 16.0, rect.center().y), egui::Align2::RIGHT_CENTER, spt.duration_formatted(), FontId::proportional(12.0), pal.text_secondary);
                        if resp.clicked() {
                            let rest = if idx + 1 < tracks.len() { tracks[idx + 1..].to_vec() } else { vec![] };
                            self.play_spotify_track(spt.clone(), rest);
                        }
                    }
                }
            }
        }
    }

    // MARK: - Library & Settings Pages

    fn render_library_tracks(&mut self, ui: &mut Ui, title: &str, subtitle: &str, tracks: &[Track], snap: &PlayerSnapshot, pal: &ConvxPalette) {
        ui.horizontal(|ui| {
            ui.vertical(|ui| {
                ui.label(RichText::new(title).size(30.0).strong());
                ui.label(RichText::new(format!("{} songs • {subtitle}", tracks.len())).color(pal.text_secondary));
            });
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if !tracks.is_empty() {
                    if ui.button("🔀 Shuffle").clicked() { self.play_list(tracks.to_vec(), 0, true); }
                    if ui.add(egui::Button::new(RichText::new(" ▶ Play ").color(Color32::WHITE).strong()).fill(pal.accent)).clicked() {
                        self.play_list(tracks.to_vec(), 0, false);
                    }
                }
                ui.add(TextEdit::singleline(&mut self.library_filter).hint_text("Filter...").desired_width(170.0));
            });
        });
        ui.add_space(12.0);
        let q = self.library_filter.trim().to_lowercase();
        let filtered: Vec<Track> = tracks
            .iter()
            .filter(|t| q.is_empty() || t.title.to_lowercase().contains(&q) || t.artist_display().to_lowercase().contains(&q))
            .cloned()
            .collect();

        if filtered.is_empty() {
            ui.label(RichText::new("No songs here yet — play, favorite, or download any song to build your library.").color(pal.text_secondary));
        } else {
            for (idx, t) in filtered.iter().enumerate() {
                self.render_track_row(ui, t, None, true, idx % 2 == 1, &filtered, snap, pal);
            }
        }
    }

    fn render_library_albums(&mut self, ui: &mut Ui, pal: &ConvxPalette) {
        ui.label(RichText::new("Albums").size(30.0).strong());
        ui.add_space(14.0);
        let albums = self.library.saved_albums.clone();
        if albums.is_empty() {
            ui.label(RichText::new("Open any album and click '+ Add Album' to save it here.").color(pal.text_secondary));
            return;
        }
        let cols = ((ui.available_width() / 178.0) as usize).max(2);
        egui::Grid::new("lib_albums").spacing(Vec2::new(16.0, 20.0)).show(ui, |ui| {
            for (i, a) in albums.iter().enumerate() {
                self.render_music_card(ui, &BrowseCardItem::Album(a.clone()), 160.0, pal);
                if (i + 1) % cols == 0 { ui.end_row(); }
            }
        });
    }

    fn render_library_artists(&mut self, ui: &mut Ui, pal: &ConvxPalette) {
        ui.label(RichText::new("Artists").size(30.0).strong());
        ui.add_space(14.0);
        let artists = self.library.saved_artists.clone();
        if artists.is_empty() {
            ui.label(RichText::new("Favorite any artist to pin them here.").color(pal.text_secondary));
            return;
        }
        let cols = ((ui.available_width() / 168.0) as usize).max(2);
        egui::Grid::new("lib_artists").spacing(Vec2::new(16.0, 20.0)).show(ui, |ui| {
            for (i, a) in artists.iter().enumerate() {
                self.render_music_card(ui, &BrowseCardItem::Artist(a.clone()), 150.0, pal);
                if (i + 1) % cols == 0 { ui.end_row(); }
            }
        });
    }

    fn render_local_music(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        ui.label(RichText::new("Local Music").size(30.0).strong());
        ui.label(RichText::new("Play MP3, M4A, FLAC, WAV, and OGG files straight from your computer").color(pal.text_secondary));
        ui.add_space(12.0);
        ui.horizontal(|ui| {
            ui.add(TextEdit::singleline(&mut self.local_folder_input).hint_text("Enter folder path (e.g. ~/Music or C:\\Music)").desired_width(340.0));
            if ui.button("+ Add Folder").clicked() {
                let mut path = self.local_folder_input.trim().to_string();
                if path.starts_with("~/") {
                    if let Some(home) = dirs::home_dir() {
                        path = home.join(&path[2..]).to_string_lossy().to_string();
                    }
                }
                if !path.is_empty() && !self.library.preferences.local_music_folders.contains(&path) {
                    self.library.preferences.local_music_folders.push(path);
                    self.save_library();
                    self.local_folder_input.clear();
                    self.trigger_local_scan();
                }
            }
            if ui.button("↻ Rescan").clicked() { self.trigger_local_scan(); }
        });
        ui.add_space(10.0);
        let tracks = self.local_tracks.clone();
        self.render_library_tracks(ui, "Local Tracks", "From your folders", &tracks, snap, pal);
    }

    fn render_history(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        ui.label(RichText::new("History & Replay Stats").size(30.0).strong());
        ui.add_space(12.0);

        let mut top: Vec<(Track, u32)> = self
            .library
            .play_counts
            .iter()
            .filter_map(|(id, c)| self.library.tracks.get(id).map(|t| (t.clone(), *c)))
            .collect();
        top.sort_by(|a, b| b.1.cmp(&a.1));

        if !top.is_empty() {
            let cards: Vec<BrowseCardItem> = top.iter().take(10).map(|(t, _)| BrowseCardItem::Song(t.clone())).collect();
            self.render_horizontal_shelf(ui, "Most Played", Some("CONVX REPLAY"), &cards, 152.0, pal);
            ui.add_space(18.0);
        }

        let recent: Vec<Track> = self.library.history.iter().take(60).filter_map(|h| self.library.tracks.get(&h.track_id).cloned()).collect();
        self.render_library_tracks(ui, "Recently Played", "Latest listening history", &recent, snap, pal);
    }

    fn render_local_playlist(&mut self, ui: &mut Ui, playlist_id: &str, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        let Some(pl) = self.library.local_playlists.iter().find(|p| p.id == playlist_id).cloned() else {
            ui.label("Playlist not found.");
            return;
        };
        let tracks: Vec<Track> = pl.track_ids.iter().filter_map(|id| self.library.tracks.get(id).cloned()).collect();
        ui.horizontal(|ui| {
            ui.label(RichText::new(&pl.name).size(30.0).strong());
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if ui.button("Delete Playlist").clicked() {
                    self.library.local_playlists.retain(|p| p.id != playlist_id);
                    self.save_library();
                    self.tab = NavTab::Songs;
                }
            });
        });
        self.render_library_tracks(ui, &pl.name, "Local Playlist", &tracks, snap, pal);
    }

    fn render_settings(&mut self, ui: &mut Ui, pal: &ConvxPalette) {
        ui.label(RichText::new("Settings").size(30.0).strong());
        ui.add_space(14.0);
        let mut changed = false;

        Frame::NONE.fill(pal.surface).corner_radius(CornerRadius::same(14)).inner_margin(Margin::same(18)).show(ui, |ui| {
            ui.label(RichText::new("Appearance & Liquid Glass").size(16.0).strong());
            ui.add_space(8.0);

            ui.horizontal(|ui| {
                ui.label("Theme:");
                for (m, name) in [(ThemeMode::Dark, "Dark"), (ThemeMode::PureBlack, "Pure Black"), (ThemeMode::Light, "Light")] {
                    if ui.selectable_label(self.library.preferences.theme == m, name).clicked() {
                        self.library.preferences.theme = m;
                        changed = true;
                    }
                }
            });

            ui.horizontal(|ui| {
                ui.label("Accent:");
                for a in [AccentStyle::AppleMusicRed, AccentStyle::ConvxBlue, AccentStyle::DynamicArtwork, AccentStyle::Emerald, AccentStyle::Orchid] {
                    if ui.selectable_label(self.library.preferences.accent == a, a.label()).clicked() {
                        self.library.preferences.accent = a;
                        changed = true;
                    }
                }
            });

            ui.horizontal(|ui| {
                ui.label("Convx Bundled Font:");
                for f in [FontStyle::GoogleSans, FontStyle::Chillax, FontStyle::Outfit, FontStyle::PlusJakarta, FontStyle::SystemClean] {
                    if ui.selectable_label(self.library.preferences.font == f, f.label()).clicked() {
                        self.library.preferences.font = f;
                        changed = true;
                    }
                }
            });

            ui.horizontal(|ui| {
                ui.label("Glass Opacity:");
                if ui.add(egui::Slider::new(&mut self.library.preferences.glass_opacity, 0.5..=0.96)).changed() {
                    changed = true;
                }
            });
        });

        ui.add_space(14.0);

        Frame::NONE.fill(pal.surface).corner_radius(CornerRadius::same(14)).inner_margin(Margin::same(18)).show(ui, |ui| {
            ui.label(RichText::new("Audio, Playback & Lyrics").size(16.0).strong());
            ui.add_space(8.0);

            ui.horizontal(|ui| {
                ui.label("Streaming Quality:");
                for (q, lbl) in [(AudioQuality::Auto, "Auto"), (AudioQuality::High, "High (AAC)"), (AudioQuality::Low, "Data Saver")] {
                    if ui.selectable_label(self.library.preferences.audio_quality == q, lbl).clicked() {
                        self.library.preferences.audio_quality = q;
                        changed = true;
                    }
                }
            });

            if ui.checkbox(&mut self.library.preferences.waveform_seek_bar, "Convx Waveform Seek Bar in Player").changed() { changed = true; }
            if ui.checkbox(&mut self.library.preferences.autoplay_radio, "Infinite Autoplay Radio").changed() { changed = true; }
            if ui.checkbox(&mut self.library.preferences.word_level_lyrics, "Word-Level Karaoke Highlight (Apple Music TTML)").changed() { changed = true; }

            ui.horizontal(|ui| {
                ui.label("Crossfade (seconds):");
                if ui.add(egui::Slider::new(&mut self.library.preferences.crossfade_seconds, 0.0..=12.0).step_by(1.0)).changed() {
                    self.engine.set_crossfade(self.library.preferences.crossfade_seconds);
                    changed = true;
                }
            });
            ui.horizontal(|ui| {
                ui.label("Playback Speed:");
                if ui.add(egui::Slider::new(&mut self.library.preferences.playback_speed, 0.5..=2.0).step_by(0.05).suffix("×")).changed() {
                    self.engine.set_speed(self.library.preferences.playback_speed);
                    changed = true;
                }
            });
        });

        ui.add_space(14.0);

        Frame::NONE.fill(pal.surface).corner_radius(CornerRadius::same(14)).inner_margin(Margin::same(18)).show(ui, |ui| {
            ui.label(RichText::new("Real-Time 10-Band Parametric Equalizer").size(16.0).strong());
            ui.add_space(8.0);
            if self.render_eq_controls(ui, pal) { changed = true; }
        });

        ui.add_space(14.0);

        Frame::NONE.fill(pal.surface).corner_radius(CornerRadius::same(14)).inner_margin(Margin::same(18)).show(ui, |ui| {
            ui.label(RichText::new("Accounts & Storage").size(16.0).strong());
            ui.add_space(8.0);
            ui.horizontal(|ui| {
                ui.label("YouTube Music:");
                if let Some(ref a) = self.library.youtube_account {
                    ui.label(RichText::new(&a.name).strong().color(pal.accent));
                    if ui.button("Sign Out").clicked() {
                        self.library.youtube_account = None;
                        self.synced_yt_playlists.clear();
                        let yt = self.yt.clone();
                        self.rt.spawn(async move { yt.configure_session(None, None, None, "US".into()).await; });
                        changed = true;
                    }
                } else if ui.button("Connect YouTube Music...").clicked() {
                    self.show_yt_dialog = true;
                }
            });
            ui.horizontal(|ui| {
                ui.label("Spotify (Free & Premium):");
                if let Some(ref s) = self.library.spotify_session {
                    ui.label(RichText::new(s.account_name.as_deref().unwrap_or("Connected")).strong().color(pal.spotify_green));
                    if ui.button("Disconnect").clicked() {
                        self.library.spotify_session = None;
                        self.spotify_playlists.clear();
                        changed = true;
                    }
                } else if ui.button("Connect Spotify...").clicked() {
                    self.show_spotify_dialog = true;
                }
            });
            ui.add_space(6.0);
            let dl_mb = self.storage.total_downloads_bytes() as f64 / (1024.0 * 1024.0);
            ui.horizontal(|ui| {
                ui.label(format!("Offline Downloads: {} tracks ({:.1} MB)", self.downloaded_ids.len(), dl_mb));
                if ui.button("Clear Artwork Cache").clicked() {
                    self.artwork.clear_cache();
                    self.set_toast("Artwork cache cleared");
                }
            });
        });

        if changed {
            self.save_library();
        }
    }

    fn render_eq_controls(&mut self, ui: &mut Ui, pal: &ConvxPalette) -> bool {
        let mut changed = false;
        ui.horizontal(|ui| {
            if ui.checkbox(&mut self.library.preferences.eq_enabled, "Enable Equalizer").changed() {
                changed = true;
            }
            ui.add_space(12.0);
            egui::ComboBox::from_id_salt("eq_preset_box")
                .selected_text(&self.library.preferences.eq_preset)
                .show_ui(ui, |ui| {
                    for (name, bands) in eq_presets() {
                        if ui.selectable_label(self.library.preferences.eq_preset == *name, *name).clicked() {
                            self.library.preferences.eq_preset = (*name).to_string();
                            self.library.preferences.eq_bands_db = *bands;
                            changed = true;
                        }
                    }
                });
        });
        ui.horizontal(|ui| {
            ui.label("Preamp:");
            if ui.add(egui::Slider::new(&mut self.library.preferences.eq_preamp_db, -12.0..=12.0).suffix(" dB")).changed() {
                changed = true;
            }
        });
        ui.add_space(6.0);
        ui.horizontal(|ui| {
            for i in 0..10 {
                ui.vertical(|ui| {
                    ui.set_width(36.0);
                    ui.label(RichText::new(format!("{:+.0}", self.library.preferences.eq_bands_db[i])).size(10.0).color(pal.text_secondary));
                    if ui.add(egui::Slider::new(&mut self.library.preferences.eq_bands_db[i], -12.0..=12.0).vertical().show_value(false)).changed() {
                        self.library.preferences.eq_preset = "Custom".into();
                        changed = true;
                    }
                    ui.label(RichText::new(EQ_LABELS[i]).size(10.0).strong().color(pal.text_muted));
                });
            }
        });
        if changed {
            self.engine.eq_params.update(
                self.library.preferences.eq_enabled,
                self.library.preferences.eq_preamp_db,
                self.library.preferences.eq_bands_db,
            );
        }
        changed
    }

    // MARK: - Reusable Apple Music / Convx Shelf, Hero Card, Music Card, Track Row

    fn pill_button(&self, ui: &mut Ui, label: &str, selected: bool, pal: &ConvxPalette) -> bool {
        let fill = if selected { pal.accent } else { pal.surface };
        let text_col = if selected { Color32::WHITE } else { pal.text_primary };
        ui.add(
            egui::Button::new(RichText::new(format!("  {label}  ")).size(12.5).strong().color(text_col))
                .fill(fill)
                .stroke(Stroke::new(1.0_f32, if selected { pal.accent } else { pal.glass_stroke }))
                .corner_radius(CornerRadius::same(16)),
        )
        .clicked()
    }

    fn render_artwork_box(&mut self, ui: &mut Ui, url: Option<&str>, size: f32, circular: bool, pal: &ConvxPalette) -> egui::Response {
        let (rect, resp) = ui.allocate_exact_size(Vec2::splat(size), Sense::click());
        let r = if circular { size * 0.5 } else { 10.0 };
        let tex_id = url.and_then(|u| self.artwork.get_or_request(u, ui.ctx()).map(|t| t.id()));

        if let Some(tid) = tex_id {
            ui.painter().image(tid, rect, Rect::from_min_max(Pos2::ZERO, Pos2::new(1.0, 1.0)), Color32::WHITE);
            if circular {
                // Soft circular ring accent
                ui.painter().circle_stroke(rect.center(), size * 0.5, Stroke::new(1.0_f32, pal.glass_stroke));
            } else {
                ui.painter().rect_stroke(rect, r, Stroke::new(1.0_f32, Color32::from_white_alpha(20)), StrokeKind::Inside);
            }
        } else {
            if circular {
                ui.painter().circle_filled(rect.center(), size * 0.5, pal.surface);
            } else {
                ui.painter().rect_filled(rect, r, pal.surface);
            }
            ui.painter().text(rect.center(), egui::Align2::CENTER_CENTER, "♫", FontId::proportional(size * 0.28), pal.text_muted);
        }

        if resp.hovered() && !circular && size >= 120.0 {
            ui.painter().rect_filled(rect, r, Color32::from_black_alpha(45));
            let play_center = Pos2::new(rect.left() + 26.0, rect.bottom() - 26.0);
            ui.painter().circle_filled(play_center, 16.0, pal.accent);
            ui.painter().text(play_center + Vec2::new(1.5, 0.0), egui::Align2::CENTER_CENTER, "▶", FontId::proportional(13.0), Color32::WHITE);
        }
        resp
    }

    fn render_hero_card(&mut self, ui: &mut Ui, item: &BrowseCardItem, pal: &ConvxPalette) {
        let (rect, resp) = ui.allocate_exact_size(Vec2::new(224.0, 268.0), Sense::click());
        let tex_id = item.artwork_url().as_deref().and_then(|u| self.artwork.get_or_request(u, ui.ctx()).map(|t| t.id()));
        let r = 16.0;
        if let Some(tid) = tex_id {
            ui.painter().image(tid, rect, Rect::from_min_max(Pos2::ZERO, Pos2::new(1.0, 1.0)), Color32::WHITE);
        } else {
            ui.painter().rect_filled(rect, r, pal.surface);
        }
        // Dark gradient scrim at bottom (matching Convx poster!)
        let scrim = Rect::from_min_max(Pos2::new(rect.left(), rect.bottom() - 96.0), rect.max);
        ui.painter().rect_filled(scrim, CornerRadius { nw: 0, ne: 0, sw: 16, se: 16 }, Color32::from_black_alpha(185));
        ui.painter().rect_stroke(rect, r, Stroke::new(1.0_f32, Color32::from_white_alpha(32)), StrokeKind::Inside);

        let title_cut: String = item.title().chars().take(24).collect();
        let sub_cut: String = item.subtitle().chars().take(28).collect();
        ui.painter().text(Pos2::new(rect.left() + 14.0, rect.bottom() - 52.0), egui::Align2::LEFT_CENTER, title_cut, FontId::proportional(15.5), Color32::WHITE);
        ui.painter().text(Pos2::new(rect.left() + 14.0, rect.bottom() - 28.0), egui::Align2::LEFT_CENTER, sub_cut, FontId::proportional(12.0), Color32::from_white_alpha(210));
        let pc = Pos2::new(rect.right() - 28.0, rect.bottom() - 38.0);
        ui.painter().circle_filled(pc, 16.0, pal.accent);
        ui.painter().text(pc + Vec2::new(1.0, 0.0), egui::Align2::CENTER_CENTER, "▶", FontId::proportional(13.0), Color32::WHITE);

        if resp.clicked() { self.open_card(item.clone()); }
    }

    fn render_music_card(&mut self, ui: &mut Ui, item: &BrowseCardItem, size: f32, pal: &ConvxPalette) {
        ui.vertical(|ui| {
            ui.set_width(size);
            let resp = self.render_artwork_box(ui, item.artwork_url().as_deref(), size, item.is_circular(), pal);
            ui.add_space(6.0);
            ui.add(egui::Label::new(RichText::new(item.title()).size(13.0).strong()).truncate());
            ui.add(egui::Label::new(RichText::new(item.subtitle()).size(11.5).color(pal.text_secondary)).truncate());
            if resp.clicked() { self.open_card(item.clone()); }
        });
    }

    fn render_horizontal_shelf(&mut self, ui: &mut Ui, title: &str, strapline: Option<&str>, items: &[BrowseCardItem], size: f32, pal: &ConvxPalette) {
        if let Some(s) = strapline {
            if !s.is_empty() {
                ui.label(RichText::new(s.to_uppercase()).size(10.0).strong().color(pal.text_muted));
            }
        }
        ui.label(RichText::new(title).size(20.0).strong());
        ui.add_space(8.0);
        ScrollArea::horizontal().id_salt(format!("shelf_{title}")).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 16.0;
                for item in items {
                    self.render_music_card(ui, item, size, pal);
                }
            });
        });
    }

    fn render_quick_picks(&mut self, ui: &mut Ui, sec: &HomeSection, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        let songs: Vec<Track> = sec.items.iter().filter_map(|i| match i { BrowseCardItem::Song(t) => Some(t.clone()), _ => None }).collect();
        ui.horizontal(|ui| {
            ui.label(RichText::new(&sec.title).size(20.0).strong());
            if !songs.is_empty() {
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    if ui.button(RichText::new("Play All").color(pal.accent).strong()).clicked() {
                        self.play_list(songs.clone(), 0, false);
                    }
                });
            }
        });
        ui.add_space(8.0);
        ScrollArea::horizontal().id_salt(format!("qp_{}", sec.title)).show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.spacing_mut().item_spacing.x = 14.0;
                for chunk in songs.chunks(4) {
                    ui.vertical(|ui| {
                        ui.set_width(310.0);
                        for t in chunk {
                            self.render_track_row(ui, t, None, true, false, &songs, snap, pal);
                        }
                    });
                }
            });
        });
    }

    fn render_track_row(
        &mut self,
        ui: &mut Ui,
        track: &Track,
        index_num: Option<usize>,
        show_art: bool,
        striped: bool,
        context_list: &[Track],
        snap: &PlayerSnapshot,
        pal: &ConvxPalette,
    ) {
        let is_cur = snap.current_track.as_ref().map(|c| c.id == track.id).unwrap_or(false);
        let (rect, resp) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 48.0), Sense::click());
        let bg = if resp.hovered() {
            pal.surface_hover
        } else if striped {
            Color32::from_rgba_unmultiplied(128, 128, 128, 10)
        } else {
            Color32::TRANSPARENT
        };
        ui.painter().rect_filled(rect, CornerRadius::same(8), bg);

        let mut x = rect.left() + 10.0;
        if show_art {
            let art_r = Rect::from_min_size(Pos2::new(x, rect.center().y - 19.0), Vec2::splat(38.0));
            if let Some(tid) = track.thumb_artwork().as_deref().and_then(|u| self.artwork.get_or_request(u, ui.ctx()).map(|t| t.id())) {
                ui.painter().image(tid, art_r, Rect::from_min_max(Pos2::ZERO, Pos2::new(1.0, 1.0)), Color32::WHITE);
            } else {
                ui.painter().rect_filled(art_r, 6.0, pal.surface);
            }
            if is_cur || resp.hovered() {
                ui.painter().rect_filled(art_r, 6.0, Color32::from_black_alpha(120));
                let glyph = if is_cur && snap.is_playing { "❚❚" } else { "▶" };
                ui.painter().text(art_r.center(), egui::Align2::CENTER_CENTER, glyph, FontId::proportional(13.0), Color32::WHITE);
            }
            x += 48.0;
        } else if let Some(n) = index_num {
            let lbl = if resp.hovered() { "▶".into() } else { format!("{n}") };
            ui.painter().text(Pos2::new(x + 10.0, rect.center().y), egui::Align2::CENTER_CENTER, lbl, FontId::proportional(12.5), if is_cur { pal.accent } else { pal.text_secondary });
            x += 30.0;
        }

        let max_chars = ((rect.width() - (x - rect.left()) - 110.0) / 7.2).max(16.0) as usize;
        let t_cut: String = track.title.chars().take(max_chars).collect();
        let a_cut: String = track.artist_display().chars().take(max_chars).collect();

        ui.painter().text(Pos2::new(x, rect.top() + 16.0), egui::Align2::LEFT_CENTER, t_cut, FontId::proportional(13.5), if is_cur { pal.accent } else { pal.text_primary });
        ui.painter().text(Pos2::new(x, rect.top() + 33.0), egui::Align2::LEFT_CENTER, a_cut, FontId::proportional(11.5), pal.text_secondary);

        // Liked heart + Offline badge + Duration on right
        let liked = self.library.liked_track_ids.contains(&track.id);
        let dl_mark = if self.downloaded_ids.contains(&track.id) { "↓ " } else { "" };
        let heart_mark = if liked { "♥  " } else { "" };
        ui.painter().text(
            Pos2::new(rect.right() - 14.0, rect.center().y),
            egui::Align2::RIGHT_CENTER,
            format!("{dl_mark}{heart_mark}{}", track.duration_formatted()),
            FontId::proportional(12.0),
            if liked { pal.accent } else { pal.text_secondary },
        );

        if resp.clicked() {
            if is_cur {
                self.engine.toggle_play_pause();
            } else {
                self.play_single(track.clone(), Some(context_list.to_vec()));
            }
        }

        resp.context_menu(|ui| {
            if ui.button("▶ Play Now").clicked() {
                self.play_single(track.clone(), Some(context_list.to_vec()));
                ui.close_menu();
            }
            if ui.button("Play Next").clicked() {
                self.engine.play_next_in_queue(track.clone());
                self.set_toast("Added to Play Next");
                ui.close_menu();
            }
            if ui.button("Add to Queue").clicked() {
                self.engine.add_to_queue(track.clone());
                self.set_toast("Added to Queue");
                ui.close_menu();
            }
            if ui.button(if liked { "Remove from Favorites" } else { "♥ Favorite" }).clicked() {
                self.toggle_like(track);
                ui.close_menu();
            }
            if !track.is_local() && ui.button("↓ Download Offline (.m4a)").clicked() {
                self.trigger_download(track.clone());
                ui.close_menu();
            }
            if !self.library.local_playlists.is_empty() {
                ui.menu_button("Add to Playlist", |ui| {
                    let pls = self.library.local_playlists.clone();
                    for pl in pls {
                        if ui.button(&pl.name).clicked() {
                            self.library.tracks.insert(track.id.clone(), track.clone());
                            if let Some(target) = self.library.local_playlists.iter_mut().find(|p| p.id == pl.id) {
                                if !target.track_ids.contains(&track.id) {
                                    target.track_ids.push(track.id.clone());
                                }
                            }
                            self.save_library();
                            self.set_toast(format!("Added to {}", pl.name));
                            ui.close_menu();
                        }
                    }
                });
            }
        });
    }

    // MARK: - macOS 26 Tahoe Floating Liquid Glass Bottom Player Pill

    fn render_floating_player_bar(&mut self, ctx: &Context, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        let screen = ctx.screen_rect();
        let left_inset = 248.0;
        let right_inset = if self.show_inspector { 342.0 } else { 20.0 };
        let avail_w = (screen.width() - left_inset - right_inset).max(600.0);
        let pill_w = avail_w.min(920.0);
        let pill_h = 68.0;
        let center_x = left_inset + avail_w * 0.5;
        let pill_rect = Rect::from_center_size(Pos2::new(center_x, screen.bottom() - pill_h * 0.5 - 14.0), Vec2::new(pill_w, pill_h));

        // Toast or Error pill floating cleanly above the player bar
        if let Some((ref msg, exp)) = self.toast {
            if Instant::now() < exp {
                egui::Area::new(egui::Id::new("convx_toast"))
                    .fixed_pos(Pos2::new(center_x - 160.0, pill_rect.top() - 40.0))
                    .order(egui::Order::Foreground)
                    .show(ctx, |ui| {
                        Frame::NONE.fill(pal.glass_fill).stroke(Stroke::new(1.0_f32, pal.glass_stroke)).corner_radius(CornerRadius::same(16)).inner_margin(Margin::symmetric(16, 6)).show(ui, |ui| {
                            ui.label(RichText::new(msg).size(12.0).strong());
                        });
                    });
            } else {
                self.toast = None;
            }
        } else if let Some(ref err) = snap.error_message {
            egui::Area::new(egui::Id::new("convx_err_toast"))
                .fixed_pos(Pos2::new(center_x - 200.0, pill_rect.top() - 40.0))
                .order(egui::Order::Foreground)
                .show(ctx, |ui| {
                    Frame::NONE.fill(Color32::from_rgb(70, 26, 26)).corner_radius(CornerRadius::same(14)).inner_margin(Margin::symmetric(14, 6)).show(ui, |ui| {
                        ui.label(RichText::new(format!("⚠ {err}")).size(11.5).color(Color32::WHITE));
                    });
                });
        }

        egui::Area::new(egui::Id::new("floating_player_pill"))
            .fixed_pos(pill_rect.min)
            .default_size(pill_rect.size())
            .order(egui::Order::Foreground)
            .show(ctx, |ui| {
                ui.set_min_size(pill_rect.size());
                paint_glass_pill(ui.painter(), pill_rect, 34.0, pal);

                ui.allocate_new_ui(egui::UiBuilder::new().max_rect(pill_rect.shrink2(Vec2::new(18.0, 8.0))), |ui| {
                    ui.horizontal_centered(|ui| {
                        // Left Transport Cluster
                        let shuf_col = if snap.is_shuffled { pal.accent } else { pal.text_secondary };
                        if ui.add(egui::Button::new(RichText::new("🔀").size(13.0).color(shuf_col)).frame(false)).clicked() {
                            self.engine.toggle_shuffle();
                        }
                        if ui.add(egui::Button::new(RichText::new("⏮").size(15.0)).frame(false)).clicked() {
                            self.engine.prev_track(self.library.preferences.audio_quality, self.library.preferences.autoplay_radio);
                        }
                        if snap.is_loading {
                            ui.spinner();
                        } else {
                            let icon = if snap.is_playing { "❚❚" } else { "▶" };
                            if ui.add(egui::Button::new(RichText::new(icon).size(18.0).strong()).frame(false)).clicked() {
                                self.engine.toggle_play_pause();
                            }
                        }
                        if ui.add(egui::Button::new(RichText::new("⏭").size(15.0)).frame(false)).clicked() {
                            self.engine.next_track(false, self.library.preferences.audio_quality, self.library.preferences.autoplay_radio);
                        }
                        let rep_lbl = match snap.repeat_mode { RepeatMode::One => "🔂", _ => "🔁" };
                        let rep_col = if snap.repeat_mode == RepeatMode::Off { pal.text_secondary } else { pal.accent };
                        if ui.add(egui::Button::new(RichText::new(rep_lbl).size(13.0).color(rep_col)).frame(false)).clicked() {
                            self.engine.cycle_repeat();
                        }

                        ui.separator();

                        // Center Artwork + Track Metadata + Scrubber/Waveform
                        let art_url = snap.current_track.as_ref().and_then(|t| t.thumb_artwork());
                        let art_resp = self.render_artwork_box(ui, art_url.as_deref(), 44.0, false, pal);
                        if art_resp.on_hover_text("Open Full-Screen Mesh Player & Lyrics").clicked() && snap.current_track.is_some() {
                            self.show_fullscreen = true;
                        }

                        ui.add_space(6.0);
                        let center_w = (pill_w - 495.0).max(190.0);
                        ui.vertical(|ui| {
                            ui.set_width(center_w);
                            ui.horizontal(|ui| {
                                if let Some(ref track) = snap.current_track {
                                    ui.add(egui::Label::new(RichText::new(&track.title).size(13.0).strong()).truncate());
                                    ui.label(RichText::new("—").size(11.0).color(pal.text_muted));
                                    ui.add(egui::Label::new(RichText::new(track.artist_display()).size(12.0).color(pal.text_secondary)).truncate());
                                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                                        let liked = self.library.liked_track_ids.contains(&track.id);
                                        if ui.add(egui::Button::new(RichText::new(if liked { "♥" } else { "♡" }).size(13.0).color(if liked { pal.accent } else { pal.text_secondary })).frame(false)).clicked() {
                                            self.toggle_like(track);
                                        }
                                        ui.label(RichText::new(&snap.quality_badge).size(9.5).strong().color(pal.text_muted));
                                    });
                                } else {
                                    ui.label(RichText::new("Not Playing — Pick any song").size(12.5).color(pal.text_secondary));
                                }
                            });

                            let progress = if snap.duration_sec > 0.0 { (snap.current_time_sec / snap.duration_sec) as f32 } else { 0.0 };
                            ui.horizontal(|ui| {
                                ui.label(RichText::new(format_time(snap.current_time_sec)).size(10.0).color(pal.text_secondary));
                                let scrub_w = (center_w - 86.0).max(80.0);
                                let sought = if self.library.preferences.waveform_seek_bar && !snap.waveform_bars.is_empty() {
                                    waveform_scrubber(ui, &snap.waveform_bars, progress, scrub_w, 16.0, pal.accent, pal.text_muted.gamma_multiply(0.45))
                                } else {
                                    apple_scrubber(ui, progress, scrub_w, 4.0, pal.accent, pal.text_muted.gamma_multiply(0.4))
                                };
                                if let Some(frac) = sought {
                                    self.engine.seek(frac as f64 * snap.duration_sec);
                                }
                                let rem = (snap.duration_sec - snap.current_time_sec).max(0.0);
                                ui.label(RichText::new(format!("-{}", format_time(rem))).size(10.0).color(pal.text_secondary));
                            });
                        });

                        ui.separator();

                        // Right Cluster: Volume, Lyrics, Queue, EQ, Full Screen
                        let mut vol = if snap.is_muted { 0.0 } else { snap.volume };
                        if ui.add(egui::Button::new(RichText::new(if snap.is_muted || vol < 0.02 { "🔇" } else { "🔊" }).size(13.0)).frame(false)).clicked() {
                            self.engine.toggle_mute();
                        }
                        if ui.add(egui::Slider::new(&mut vol, 0.0..=1.0).show_value(false)).changed() {
                            self.engine.set_volume(vol);
                        }

                        let lyr_col = if self.show_inspector && self.inspector_mode == InspectorMode::Lyrics { pal.accent } else { pal.text_secondary };
                        if ui.add(egui::Button::new(RichText::new("❝").size(15.0).color(lyr_col)).frame(false)).on_hover_text("Synced Lyrics").clicked() {
                            if self.show_inspector && self.inspector_mode == InspectorMode::Lyrics {
                                self.show_inspector = false;
                            } else {
                                self.inspector_mode = InspectorMode::Lyrics;
                                self.show_inspector = true;
                            }
                        }
                        let q_col = if self.show_inspector && self.inspector_mode == InspectorMode::Queue { pal.accent } else { pal.text_secondary };
                        if ui.add(egui::Button::new(RichText::new("☰").size(14.0).color(q_col)).frame(false)).on_hover_text("Playing Next Queue").clicked() {
                            if self.show_inspector && self.inspector_mode == InspectorMode::Queue {
                                self.show_inspector = false;
                            } else {
                                self.inspector_mode = InspectorMode::Queue;
                                self.show_inspector = true;
                            }
                        }
                        let eq_col = if self.library.preferences.eq_enabled { pal.accent } else { pal.text_secondary };
                        if ui.add(egui::Button::new(RichText::new("🎚").size(13.0).color(eq_col)).frame(false)).on_hover_text("Equalizer & Sleep Timer").clicked() {
                            self.show_eq_popup = !self.show_eq_popup;
                        }
                        if ui.add(egui::Button::new(RichText::new("⤢").size(14.0).color(pal.text_secondary)).frame(false)).on_hover_text("Full-Screen Player").clicked() && snap.current_track.is_some() {
                            self.show_fullscreen = true;
                        }
                    });
                });
            });
    }

    // MARK: - Right-Hand macOS Music.app Inspector Drawer (Synced Lyrics & Playing Next)

    fn render_inspector(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        ui.horizontal(|ui| {
            if self.pill_button(ui, "Lyrics", self.inspector_mode == InspectorMode::Lyrics, pal) {
                self.inspector_mode = InspectorMode::Lyrics;
            }
            if self.pill_button(ui, "Playing Next", self.inspector_mode == InspectorMode::Queue, pal) {
                self.inspector_mode = InspectorMode::Queue;
            }
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if ui.add(egui::Button::new("✕").frame(false)).clicked() {
                    self.show_inspector = false;
                }
            });
        });
        ui.separator();

        match self.inspector_mode {
            InspectorMode::Lyrics => {
                self.render_synced_lyrics_list(ui, snap, 17.5, false, pal);
            }
            InspectorMode::Queue => {
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Playing Next").size(14.0).strong());
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui.small_button("Clear").clicked() { self.engine.clear_up_next(); }
                        let ap = self.library.preferences.autoplay_radio;
                        if ui.selectable_label(ap, "∞ Autoplay").clicked() {
                            self.library.preferences.autoplay_radio = !ap;
                            self.save_library();
                        }
                    });
                });
                ui.add_space(6.0);
                ScrollArea::vertical().id_salt("queue_scroll").show(ui, |ui| {
                    for (idx, t) in snap.queue.iter().enumerate() {
                        let is_cur = idx as isize == snap.current_index;
                        let (rect, resp) = ui.allocate_exact_size(Vec2::new(ui.available_width(), 42.0), Sense::click());
                        if is_cur || resp.hovered() {
                            ui.painter().rect_filled(rect, 7.0, if is_cur { pal.accent.gamma_multiply(0.2) } else { pal.surface_hover });
                        }
                        let t_cut: String = t.title.chars().take(28).collect();
                        let a_cut: String = t.artist_display().chars().take(28).collect();
                        ui.painter().text(Pos2::new(rect.left() + 10.0, rect.top() + 14.0), egui::Align2::LEFT_CENTER, t_cut, FontId::proportional(12.5), if is_cur { pal.accent } else { pal.text_primary });
                        ui.painter().text(Pos2::new(rect.left() + 10.0, rect.top() + 29.0), egui::Align2::LEFT_CENTER, a_cut, FontId::proportional(11.0), pal.text_secondary);
                        if resp.clicked() {
                            self.engine.jump_to_index(idx, self.library.preferences.audio_quality, self.library.preferences.autoplay_radio);
                        }
                        resp.context_menu(|ui| {
                            if ui.button("Remove from Queue").clicked() {
                                self.engine.remove_from_queue(idx);
                                ui.close_menu();
                            }
                        });
                    }
                    ui.add_space(90.0);
                });
            }
        }
    }

    fn render_synced_lyrics_list(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, font_size: f32, fullscreen: bool, pal: &ConvxPalette) {
        if self.lyrics_loading {
            ui.horizontal(|ui| { ui.spinner(); ui.label(RichText::new("Fetching Apple Music TTML lyrics...").color(if fullscreen { Color32::WHITE } else { pal.text_secondary })); });
            return;
        }
        let Some(lyrics) = self.current_lyrics.clone() else {
            ui.label(RichText::new("No synced lyrics available for this track.").color(if fullscreen { Color32::from_white_alpha(180) } else { pal.text_secondary }));
            return;
        };

        let active_idx = if lyrics.is_synced {
            lyrics.lines.iter().enumerate().rev().find(|(_, l)| snap.current_time_sec >= l.start_sec - 0.12).map(|(i, _)| i)
        } else {
            None
        };

        let base_col = if fullscreen { Color32::WHITE } else { pal.text_primary };

        ScrollArea::vertical().id_salt(if fullscreen { "fs_lyrics" } else { "insp_lyrics" }).show(ui, |ui| {
            ui.add_space(if fullscreen { 40.0 } else { 10.0 });
            for (idx, line) in lyrics.lines.iter().enumerate() {
                let is_active = active_idx == Some(idx);
                let align = if line.voice_side == VoiceSide::Trailing { Layout::top_down(Align::Max) } else { Layout::top_down(Align::Min) };
                ui.with_layout(align, |ui| {
                    let resp = if is_active && self.library.preferences.word_level_lyrics && !line.words.is_empty() {
                        let mut job = egui::text::LayoutJob::default();
                        for (wi, w) in line.words.iter().enumerate() {
                            let prog = if snap.current_time_sec >= w.end_sec {
                                1.0
                            } else if snap.current_time_sec <= w.start_sec {
                                0.0
                            } else {
                                ((snap.current_time_sec - w.start_sec) / (w.end_sec - w.start_sec).max(0.05)).clamp(0.0, 1.0)
                            };
                            let alpha = ((0.38 + 0.62 * prog) * 255.0) as u8;
                            let col = Color32::from_rgba_unmultiplied(base_col.r(), base_col.g(), base_col.b(), alpha);
                            let txt = if wi == 0 { w.text.clone() } else { format!(" {}", w.text) };
                            job.append(&txt, 0.0, egui::TextFormat::simple(FontId::proportional(font_size + 2.0), col));
                        }
                        ui.add(egui::Label::new(job).sense(Sense::click()))
                    } else {
                        let alpha: u8 = if !lyrics.is_synced { 230 } else if is_active { 255 } else { 95 };
                        let col = Color32::from_rgba_unmultiplied(base_col.r(), base_col.g(), base_col.b(), alpha);
                        ui.add(egui::Label::new(RichText::new(&line.text).size(if is_active { font_size + 2.0 } else { font_size }).strong().color(col)).sense(Sense::click()))
                    };

                    if let Some(ref bg) = line.background_text {
                        let a: u8 = if is_active { 175 } else { 70 };
                        ui.label(RichText::new(bg).size(font_size * 0.62).italics().color(Color32::from_rgba_unmultiplied(base_col.r(), base_col.g(), base_col.b(), a)));
                    }

                    if resp.clicked() && lyrics.is_synced {
                        self.engine.seek(line.start_sec);
                    }
                    if is_active {
                        resp.scroll_to_me(Some(Align::Center));
                    }
                });
                ui.add_space(if fullscreen { 18.0 } else { 11.0 });
            }
            ui.add_space(20.0);
            ui.label(RichText::new(format!("Lyrics: {}", lyrics.provider)).size(11.0).color(if fullscreen { Color32::from_white_alpha(130) } else { pal.text_muted }));
            ui.add_space(120.0);
        });
    }

    // MARK: - Full-Screen Convx 4-Color Mesh Gradient Player & Flow Lyrics

    fn render_fullscreen_player(&mut self, ui: &mut Ui, snap: &PlayerSnapshot, pal: &ConvxPalette, art_pal: ArtworkPalette) {
        let rect = ui.max_rect();
        paint_mesh_gradient(ui.painter(), rect, art_pal, ui.input(|i| i.time));

        Frame::NONE.inner_margin(Margin::same(28)).show(ui, |ui| {
            // Top bar
            ui.horizontal(|ui| {
                if ui.add(egui::Button::new(RichText::new("  ⌄ Close  ").color(Color32::WHITE).strong()).fill(Color32::from_white_alpha(32)).corner_radius(CornerRadius::same(16))).clicked() {
                    self.show_fullscreen = false;
                }
                ui.add_space(24.0);
                for (mode, lbl) in [(FullScreenPane::Lyrics, "Lyrics"), (FullScreenPane::Queue, "Up Next"), (FullScreenPane::Ambient, "Ambient")] {
                    let sel = self.fullscreen_pane == mode;
                    if ui.add(egui::Button::new(RichText::new(format!("  {lbl}  ")).color(if sel { Color32::BLACK } else { Color32::WHITE }).strong()).fill(if sel { Color32::WHITE } else { Color32::from_white_alpha(28) }).corner_radius(CornerRadius::same(16))).clicked() {
                        self.fullscreen_pane = mode;
                    }
                }
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    ui.label(RichText::new(&snap.quality_badge).size(11.5).strong().color(Color32::from_white_alpha(210)));
                });
            });

            ui.add_space(24.0);

            ui.columns(if self.fullscreen_pane == FullScreenPane::Ambient { 1 } else { 2 }, |cols| {
                // Left Column: Giant Artwork + Transport
                cols[0].vertical_centered(|ui| {
                    let art_size = if self.fullscreen_pane == FullScreenPane::Ambient { 380.0 } else { 320.0 };
                    let art_url = snap.current_track.as_ref().and_then(|t| t.high_res_artwork());
                    let _ = self.render_artwork_box(ui, art_url.as_deref(), art_size, false, pal);
                    ui.add_space(18.0);
                    if let Some(ref t) = snap.current_track {
                        ui.label(RichText::new(&t.title).size(22.0).strong().color(Color32::WHITE));
                        ui.label(RichText::new(t.artist_display()).size(15.0).color(Color32::from_white_alpha(190)));
                    }
                    ui.add_space(14.0);
                    let progress = if snap.duration_sec > 0.0 { (snap.current_time_sec / snap.duration_sec) as f32 } else { 0.0 };
                    let sought = if self.library.preferences.waveform_seek_bar && !snap.waveform_bars.is_empty() {
                        waveform_scrubber(ui, &snap.waveform_bars, progress, art_size, 22.0, Color32::WHITE, Color32::from_white_alpha(70))
                    } else {
                        apple_scrubber(ui, progress, art_size, 6.0, Color32::WHITE, Color32::from_white_alpha(65))
                    };
                    if let Some(f) = sought { self.engine.seek(f as f64 * snap.duration_sec); }

                    ui.horizontal(|ui| {
                        ui.set_width(art_size);
                        ui.label(RichText::new(format_time(snap.current_time_sec)).size(11.5).color(Color32::from_white_alpha(180)));
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            ui.label(RichText::new(format!("-{}", format_time((snap.duration_sec - snap.current_time_sec).max(0.0)))).size(11.5).color(Color32::from_white_alpha(180)));
                        });
                    });
                    ui.add_space(12.0);
                    ui.horizontal(|ui| {
                        ui.spacing_mut().item_spacing.x = 24.0;
                        if ui.add(egui::Button::new(RichText::new("⏮").size(26.0).color(Color32::WHITE)).frame(false)).clicked() {
                            self.engine.prev_track(self.library.preferences.audio_quality, self.library.preferences.autoplay_radio);
                        }
                        let play_icon = if snap.is_playing { "❚❚" } else { "▶" };
                        if ui.add(egui::Button::new(RichText::new(play_icon).size(34.0).color(Color32::WHITE)).frame(false)).clicked() {
                            self.engine.toggle_play_pause();
                        }
                        if ui.add(egui::Button::new(RichText::new("⏭").size(26.0).color(Color32::WHITE)).frame(false)).clicked() {
                            self.engine.next_track(false, self.library.preferences.audio_quality, self.library.preferences.autoplay_radio);
                        }
                    });
                });

                // Right Column: Giant Synced Flow Lyrics or Queue
                if cols.len() > 1 {
                    match self.fullscreen_pane {
                        FullScreenPane::Lyrics => {
                            self.render_synced_lyrics_list(&mut cols[1], snap, 26.0, true, pal);
                        }
                        FullScreenPane::Queue => {
                            cols[1].label(RichText::new("Playing Next").size(20.0).strong().color(Color32::WHITE));
                            ScrollArea::vertical().id_salt("fs_queue").show(&mut cols[1], |ui| {
                                for (idx, t) in snap.queue.iter().enumerate() {
                                    let cur = idx as isize == snap.current_index;
                                    if ui.add(egui::Button::new(RichText::new(format!("{} — {}", t.title, t.artist_display())).size(14.0).color(if cur { pal.accent } else { Color32::WHITE })).frame(false)).clicked() {
                                        self.engine.jump_to_index(idx, self.library.preferences.audio_quality, self.library.preferences.autoplay_radio);
                                    }
                                }
                            });
                        }
                        FullScreenPane::Ambient => {}
                    }
                }
            });
        });
    }

    // MARK: - Frosted Liquid Glass Modal Sheets (Matches ConvxMac's Native Sheet & Popover Design)

    fn render_glass_sheet(
        &mut self,
        ctx: &Context,
        id: &str,
        title: &str,
        width: f32,
        pal: &ConvxPalette,
        open_flag: &mut bool,
        add_contents: impl FnOnce(&mut Self, &mut Ui),
    ) {
        let screen = ctx.screen_rect();
        let esc = ctx.input(|i| i.key_pressed(Key::Escape));
        if esc {
            *open_flag = false;
            return;
        }
        // Subtle blurred-feel scrim overlay
        egui::Area::new(egui::Id::new(format!("{id}_scrim")))
            .fixed_pos(screen.min)
            .order(egui::Order::Middle)
            .show(ctx, |ui| {
                let (_, resp) = ui.allocate_exact_size(screen.size(), Sense::click());
                ui.painter().rect_filled(screen, 0.0, Color32::from_black_alpha(if pal.is_dark { 130 } else { 70 }));
                if resp.clicked() {
                    *open_flag = false;
                }
            });

        let mut close_clicked = false;
        egui::Area::new(egui::Id::new(format!("{id}_sheet")))
            .anchor(egui::Align2::CENTER_CENTER, Vec2::ZERO)
            .order(egui::Order::Foreground)
            .show(ctx, |ui| {
                let frame = Frame::NONE
                    .fill(pal.glass_fill)
                    .stroke(Stroke::new(1.0_f32, pal.glass_stroke))
                    .corner_radius(CornerRadius::same(20))
                    .inner_margin(Margin::same(22));
                frame.show(ui, |ui| {
                    ui.set_width(width);
                    ui.horizontal(|ui| {
                        ui.label(RichText::new(title).size(17.0).strong());
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            if ui
                                .add(
                                    egui::Button::new(RichText::new("✕").size(12.0).color(pal.text_secondary))
                                        .fill(pal.surface_hover)
                                        .corner_radius(CornerRadius::same(12)),
                                )
                                .clicked()
                            {
                                close_clicked = true;
                            }
                        });
                    });
                    ui.add_space(6.0);
                    ui.separator();
                    ui.add_space(10.0);
                    add_contents(self, ui);
                });
            });
        if close_clicked {
            *open_flag = false;
        }
    }

    fn render_dialogs(&mut self, ctx: &Context, snap: &PlayerSnapshot, pal: &ConvxPalette) {
        if self.show_eq_popup {
            let mut open = true;
            self.render_glass_sheet(ctx, "eq_sheet", "Equalizer & Sleep Timer", 460.0, pal, &mut open, |app, ui| {
                if app.render_eq_controls(ui, pal) {
                    app.save_library();
                }
                ui.add_space(8.0);
                ui.separator();
                ui.add_space(6.0);
                ui.label(RichText::new("Sleep Timer").strong());
                ui.add_space(4.0);
                ui.horizontal(|ui| {
                    for mins in [15u64, 30, 45, 60] {
                        if ui.button(format!("{mins}m")).clicked() {
                            app.engine.set_sleep_minutes(Some(mins), false);
                            app.set_toast(format!("Sleep timer: {mins} min"));
                        }
                    }
                    if ui.button("End Track").clicked() {
                        app.engine.set_sleep_minutes(None, true);
                        app.set_toast("Will pause after current track");
                    }
                    if snap.sleep_timer_end.is_some() || snap.sleep_end_of_track {
                        if ui.button("Off").clicked() {
                            app.engine.set_sleep_minutes(None, false);
                        }
                    }
                });
            });
            if !open { self.show_eq_popup = false; }
        }

        if self.show_spotify_dialog {
            let mut open = true;
            let mut close_after = false;
            self.render_glass_sheet(ctx, "spotify_sheet", "Connect Spotify (Free or Premium)", 480.0, pal, &mut open, |app, ui| {
                ui.label("Works with any non-premium (Free) or Premium Spotify account:");
                ui.add_space(6.0);
                ui.label(RichText::new("1. Click 'Open Spotify Web' and sign into your Free or Premium account.").size(12.0).color(pal.text_secondary));
                ui.label(RichText::new("2. Copy your 'sp_dc' cookie (or '/api/token' accessToken) from browser Storage/Cookies.").size(12.0).color(pal.text_secondary));
                ui.label(RichText::new("3. Paste it below and click Connect.").size(12.0).color(pal.text_secondary));
                ui.add_space(10.0);
                ui.add(TextEdit::singleline(&mut app.spotify_cookie_input).hint_text("Paste sp_dc cookie or Bearer accessToken...").desired_width(f32::INFINITY));
                ui.add_space(12.0);
                ui.horizontal(|ui| {
                    if ui.button("Open open.spotify.com").clicked() {
                        let _ = webbrowser::open("https://open.spotify.com/");
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui.add(egui::Button::new(RichText::new("  Connect  ").color(Color32::WHITE).strong()).fill(pal.spotify_green).corner_radius(CornerRadius::same(14))).clicked() {
                            let raw = app.spotify_cookie_input.clone();
                            let sp = app.spotify_client.clone();
                            let tx = app.tx.clone();
                            app.spotify_error = None;
                            app.rt.spawn(async move {
                                let _ = tx.send(BgEvent::SpotifyConnected(sp.connect_with_sp_dc_or_token(&raw).await));
                            });
                            app.spotify_cookie_input.clear();
                            close_after = true;
                        }
                    });
                });
            });
            if !open || close_after { self.show_spotify_dialog = false; }
        }

        if self.show_yt_dialog {
            let mut open = true;
            let mut close_after = false;
            self.render_glass_sheet(ctx, "yt_sheet", "Sign in to YouTube Music", 480.0, pal, &mut open, |app, ui| {
                ui.label("Optional — ad-free playback works even signed out. Sign in to sync playlists, Liked Songs, and personalized Home.");
                ui.add_space(6.0);
                ui.label(RichText::new("Open music.youtube.com, sign in with Google, then paste your Cookie header below:").size(12.0).color(pal.text_secondary));
                ui.add_space(8.0);
                ui.add(TextEdit::multiline(&mut app.yt_cookie_input).desired_rows(3).desired_width(f32::INFINITY).hint_text("SAPISID=...; SID=...; ..."));
                ui.add_space(12.0);
                ui.horizontal(|ui| {
                    if ui.button("Open music.youtube.com").clicked() {
                        let _ = webbrowser::open("https://music.youtube.com/");
                    }
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        if ui.add(egui::Button::new(RichText::new("  Sign In  ").color(Color32::WHITE).strong()).fill(pal.accent).corner_radius(CornerRadius::same(14))).clicked() {
                            let clean = crate::api::innertube::sanitize_cookie_string(&app.yt_cookie_input);
                            app.library.youtube_account = Some(YouTubeAccount {
                                name: "YouTube Music".into(),
                                handle: None,
                                avatar_url: None,
                                cookie: clean.clone(),
                                visitor_data: None,
                                data_sync_id: None,
                            });
                            app.save_library();
                            let yt = app.yt.clone();
                            let cc = app.library.preferences.country_code.clone();
                            let tx = app.tx.clone();
                            app.rt.spawn(async move {
                                yt.configure_session(Some(clean), None, None, cc).await;
                                let res = async {
                                    let (n, h, a) = yt.fetch_account_profile().await?;
                                    let pls = yt.fetch_library_playlists().await.unwrap_or_default();
                                    Ok((n, h, a, pls))
                                }.await;
                                let _ = tx.send(BgEvent::YouTubeConnected(res));
                            });
                            app.yt_cookie_input.clear();
                            close_after = true;
                        }
                    });
                });
            });
            if !open || close_after { self.show_yt_dialog = false; }
        }

        if self.show_new_playlist_dialog {
            let mut open = true;
            let mut close_after = false;
            self.render_glass_sheet(ctx, "new_pl_sheet", "New Playlist", 360.0, pal, &mut open, |app, ui| {
                ui.add(TextEdit::singleline(&mut app.new_playlist_name).hint_text("Playlist Name").desired_width(f32::INFINITY));
                ui.add_space(12.0);
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    if ui.add(egui::Button::new(RichText::new("  Create  ").color(Color32::WHITE).strong()).fill(pal.accent).corner_radius(CornerRadius::same(14))).clicked() {
                        let name = app.new_playlist_name.trim().to_string();
                        if !name.is_empty() {
                            let id = uuid::Uuid::new_v4().to_string();
                            app.library.local_playlists.insert(0, LocalPlaylist {
                                id: id.clone(),
                                name,
                                description: String::new(),
                                track_ids: vec![],
                                created_epoch: chrono::Utc::now().timestamp(),
                            });
                            app.save_library();
                            app.tab = NavTab::LocalPlaylist(id);
                            close_after = true;
                        }
                    }
                });
            });
            if !open || close_after { self.show_new_playlist_dialog = false; }
        }
    }
}
