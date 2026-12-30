use crate::api::innertube::InnerTubeClient;
use crate::models::*;
use base64::Engine;
use regex::Regex;
use reqwest::Client;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::RwLock;
use uuid::Uuid;

// MARK: - Pure-Rust Non-Premium (Free & Premium) Spotify Pathfinder GraphQL + REST Client
// Works identically across macOS (ARM/x64), Linux (ARM/x64), and Windows (x64/ARM64) with zero WebView overhead!

#[derive(Default)]
struct SpotifyState {
    sp_dc: Option<String>,
    access_token: Option<String>,
    client_id: String,
    expires_at_ms: i64,
    client_token: Option<(String, String, Instant)>,
    hashes: HashMap<String, String>,
    matched_cache: HashMap<String, Track>,
}

#[derive(Clone)]
pub struct SpotifyClient {
    http: Client,
    state: Arc<RwLock<SpotifyState>>,
    visitor_id: String,
}

const SPOTIFY_UA: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15";
const GQL_URL: &str = "https://api-partner.spotify.com/pathfinder/v2/query";
const REST_BASE: &str = "https://api.spotify.com/v1";

impl SpotifyClient {
    pub fn new() -> Self {
        let mut hashes = HashMap::new();
        hashes.insert("profileAttributes".into(), "08ffb4730af3746e04a8301396f20875dbbce10c75243803091a9274eacc8ac0".into());
        hashes.insert("libraryV3".into(), "83c39c86ce0bd2f045ba068154ef1bf7a75483951fa1c7f1bf28a77b9540f38c".into());
        hashes.insert("fetchPlaylist".into(), "5c94045b048151be305a86df3e5c339309cbe07082e2f7975dbf14b055b06e6b".into());
        hashes.insert("fetchLibraryTracks".into(), "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240".into());
        hashes.insert("home".into(), "b15801631eddd11480e2ffff75f2e7e68678c3f2fa4e9893829ee6b7dff1ff0b".into());

        let http = Client::builder()
            .timeout(Duration::from_secs(20))
            .user_agent(SPOTIFY_UA)
            .build()
            .expect("spotify http");

        Self {
            http,
            state: Arc::new(RwLock::new(SpotifyState {
                hashes,
                ..Default::default()
            })),
            visitor_id: Uuid::new_v4().simple().to_string(),
        }
    }

    pub async fn configure(&self, session: Option<&SpotifySession>) {
        let mut st = self.state.write().await;
        if let Some(s) = session {
            st.sp_dc = if s.sp_dc.is_empty() { None } else { Some(s.sp_dc.clone()) };
            st.access_token = s.access_token.clone().filter(|t| !t.is_empty());
            st.client_id = s.client_id.clone().unwrap_or_default();
            st.expires_at_ms = s.expires_at_ms;
        } else {
            st.sp_dc = None;
            st.access_token = None;
            st.client_id.clear();
            st.expires_at_ms = 0;
        }
    }

    /// Connects with an `sp_dc` cookie (or direct Bearer access token!) from a Free or Premium Spotify account.
    pub async fn connect_with_sp_dc_or_token(&self, input: &str) -> Result<SpotifySession, String> {
        let clean = input.trim().trim_start_matches("sp_dc=").trim_start_matches("Bearer ").trim();
        if clean.is_empty() {
            return Err("Please paste your Spotify sp_dc cookie (or web access token).".into());
        }

        // If user pasted a direct Spotify Bearer token (starts with BQD/BQB/BQA), use directly!
        if clean.starts_with("BQ") && clean.len() > 80 {
            let mut st = self.state.write().await;
            st.access_token = Some(clean.to_string());
            st.expires_at_ms = now_ms() + 3_300_000;
            drop(st);
            let (name, avatar) = self.fetch_profile().await?;
            return Ok(SpotifySession {
                sp_dc: String::new(),
                access_token: Some(clean.to_string()),
                client_id: None,
                expires_at_ms: now_ms() + 3_300_000,
                account_name: Some(name),
                account_avatar_url: avatar,
            });
        }

        // Exchange sp_dc cookie for web player access token via open.spotify.com/get_access_token & /api/token
        let (token, client_id, exp_ms) = self.exchange_sp_dc(clean).await?;
        {
            let mut st = self.state.write().await;
            st.sp_dc = Some(clean.to_string());
            st.access_token = Some(token.clone());
            st.client_id = client_id.clone();
            st.expires_at_ms = exp_ms;
        }
        let (name, avatar) = self.fetch_profile().await.unwrap_or(("Spotify User".into(), None));
        Ok(SpotifySession {
            sp_dc: clean.to_string(),
            access_token: Some(token),
            client_id: if client_id.is_empty() { None } else { Some(client_id) },
            expires_at_ms: exp_ms,
            account_name: Some(name),
            account_avatar_url: avatar,
        })
    }

    async fn exchange_sp_dc(&self, sp_dc: &str) -> Result<(String, String, i64), String> {
        let cookie_hdr = format!("sp_dc={sp_dc}");

        // 1. Check open.spotify.com HTML #session or embedded token
        if let Ok(resp) = self
            .http
            .get("https://open.spotify.com/")
            .header("Cookie", &cookie_hdr)
            .header("Accept", "text/html,application/xhtml+xml")
            .send()
            .await
        {
            if let Ok(html) = resp.text().await {
                if let Ok(re) = Regex::new(r#"<script[^>]*id="session"[^>]*>([^<]+)</script>"#) {
                    if let Some(cap) = re.captures(&html) {
                        if let Ok(val) = serde_json::from_str::<Value>(&cap[1]) {
                            let is_anon = val.get("isAnonymous").and_then(|v| v.as_bool()).unwrap_or(true);
                            if !is_anon {
                                if let Some(tok) = val.get("accessToken").and_then(|v| v.as_str()) {
                                    let cid = val.get("clientId").and_then(|v| v.as_str()).unwrap_or("").to_string();
                                    let exp = val.get("accessTokenExpirationTimestampMs").and_then(|v| v.as_i64()).unwrap_or(now_ms() + 3_300_000);
                                    return Ok((tok.to_string(), cid, exp));
                                }
                            }
                        }
                    }
                }
            }
        }

        // 2. Try Spotify's get_access_token endpoint
        for url in [
            "https://open.spotify.com/get_access_token?reason=transport&productType=web_player",
            "https://open.spotify.com/api/token?reason=init&productType=web-player",
        ] {
            if let Ok(resp) = self
                .http
                .get(url)
                .header("Cookie", &cookie_hdr)
                .header("Referer", "https://open.spotify.com/")
                .header("App-Platform", "WebPlayer")
                .send()
                .await
            {
                if resp.status().is_success() {
                    if let Ok(val) = resp.json::<Value>().await {
                        let is_anon = val.get("isAnonymous").and_then(|v| v.as_bool()).unwrap_or(false);
                        if !is_anon {
                            if let Some(tok) = val.get("accessToken").and_then(|v| v.as_str()) {
                                if !tok.is_empty() {
                                    let cid = val.get("clientId").and_then(|v| v.as_str()).unwrap_or("").to_string();
                                    let exp = val.get("accessTokenExpirationTimestampMs").and_then(|v| v.as_i64()).unwrap_or(now_ms() + 3_300_000);
                                    return Ok((tok.to_string(), cid, exp));
                                }
                            }
                        }
                    }
                }
            }
        }

        Err("Spotify rejected direct cookie exchange (TOTP required). Paste your live Web Player Bearer token (from open.spotify.com Network → /api/token → accessToken) or a fresh sp_dc cookie.".into())
    }

    pub async fn fetch_profile(&self) -> Result<(String, Option<String>), String> {
        if let Ok(val) = self.gql_post("profileAttributes", json!({})).await {
            if let Some(p) = val.pointer("/data/me/profile") {
                let name = p.get("name").and_then(|v| v.as_str()).unwrap_or("Spotify User").to_string();
                let avatar = best_img(p.pointer("/avatar/sources"));
                return Ok((name, avatar));
            }
        }
        let val = self.rest_get("/me").await?;
        let name = val.get("display_name").and_then(|v| v.as_str()).unwrap_or("Spotify User").to_string();
        let avatar = best_img(val.get("images"));
        Ok((name, avatar))
    }

    pub async fn fetch_home_feed(&self) -> Result<Vec<SpotifyHomeShelf>, String> {
        let vars = json!({
            "homeEndUserIntegration": "INTEGRATION_WEB_PLAYER",
            "timeZone": "UTC",
            "sp_t": self.visitor_id,
            "facet": "",
            "sectionItemsLimit": 12,
            "includeEpisodeContentRatingsV2": true
        });
        let val = self.gql_post("home", vars).await?;
        let sections = val
            .pointer("/data/home/sectionContainer/sections/items")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let mut shelves = Vec::new();
        for sec in &sections {
            let Some(title) = sec.pointer("/data/title/transformedLabel").and_then(|v| v.as_str()) else { continue };
            if title.is_empty() { continue; }
            let mut items = Vec::new();
            if let Some(arr) = sec.pointer("/sectionItems/items").and_then(|v| v.as_array()) {
                for r in arr {
                    let Some(uri) = r.get("uri").and_then(|v| v.as_str()) else { continue };
                    let Some(cd) = r.pointer("/content/data") else { continue };
                    match cd.get("__typename").and_then(|v| v.as_str()) {
                        Some("Playlist") => {
                            let name = cd.get("name").and_then(|v| v.as_str()).unwrap_or("");
                            if !name.is_empty() {
                                items.push(SpotifyHomeItem {
                                    uri: uri.into(),
                                    kind: "playlist".into(),
                                    title: name.into(),
                                    artwork_url: best_img(cd.pointer("/images/items/0/sources")),
                                });
                            }
                        }
                        Some("Album") => {
                            let name = cd.get("name").and_then(|v| v.as_str()).unwrap_or("");
                            if !name.is_empty() {
                                items.push(SpotifyHomeItem {
                                    uri: uri.into(),
                                    kind: "album".into(),
                                    title: name.into(),
                                    artwork_url: best_img(cd.pointer("/coverArt/sources")),
                                });
                            }
                        }
                        Some("Artist") => {
                            let name = cd.pointer("/profile/name").and_then(|v| v.as_str()).unwrap_or("");
                            if !name.is_empty() {
                                items.push(SpotifyHomeItem {
                                    uri: uri.into(),
                                    kind: "artist".into(),
                                    title: name.into(),
                                    artwork_url: best_img(cd.pointer("/visuals/avatarImage/sources")),
                                });
                            }
                        }
                        _ => {}
                    }
                }
            }
            if !items.is_empty() {
                shelves.push(SpotifyHomeShelf { title: title.into(), items });
            }
        }
        Ok(shelves)
    }

    pub async fn fetch_playlists(&self) -> Result<Vec<SpotifyPlaylist>, String> {
        // Try Pathfinder libraryV3 first, then REST /v1/me/playlists fallback
        let vars = json!({
            "filters": ["Playlists"],
            "order": null,
            "textFilter": "",
            "features": ["LIKED_SONGS", "YOUR_EPISODES_V2", "PRERELEASES", "EVENTS"],
            "limit": 50,
            "offset": 0,
            "flatten": true,
            "expandedFolders": [],
            "folderUri": null,
            "includeFoldersWhenFlattening": false
        });
        if let Ok(val) = self.gql_post("libraryV3", vars).await {
            if let Some(items) = val.pointer("/data/me/libraryV3/items").and_then(|v| v.as_array()) {
                let mut out = Vec::new();
                let mut seen = HashSet::new();
                for entry in items {
                    let Some(wrapper) = entry.get("item") else { continue };
                    if wrapper.get("__typename").and_then(|v| v.as_str()) != Some("PlaylistResponseWrapper") { continue; }
                    let Some(data) = wrapper.get("data") else { continue };
                    let Some(uri) = wrapper.get("_uri").and_then(|v| v.as_str()) else { continue };
                    let pid = uri.rsplit(':').next().unwrap_or(uri).to_string();
                    if !seen.insert(pid.clone()) { continue; }
                    out.push(SpotifyPlaylist {
                        id: pid,
                        name: data.get("name").and_then(|v| v.as_str()).unwrap_or("Playlist").into(),
                        owner_name: data.pointer("/ownerV2/data/name").and_then(|v| v.as_str()).map(String::from),
                        track_count: data.pointer("/content/totalCount").and_then(|v| v.as_u64()).map(|n| n as u32),
                        artwork_url: best_img(data.pointer("/images/items/0/sources")),
                        is_liked_songs: false,
                    });
                }
                if !out.is_empty() { return Ok(out); }
            }
        }

        let val = self.rest_get("/me/playlists?limit=50&offset=0").await?;
        let mut out = Vec::new();
        if let Some(items) = val.get("items").and_then(|v| v.as_array()) {
            for d in items {
                let Some(id) = d.get("id").and_then(|v| v.as_str()) else { continue };
                out.push(SpotifyPlaylist {
                    id: id.into(),
                    name: d.get("name").and_then(|v| v.as_str()).unwrap_or("Playlist").into(),
                    owner_name: d.pointer("/owner/display_name").and_then(|v| v.as_str()).map(String::from),
                    track_count: d.pointer("/tracks/total").and_then(|v| v.as_u64()).map(|n| n as u32),
                    artwork_url: best_img(d.get("images")),
                    is_liked_songs: false,
                });
            }
        }
        Ok(out)
    }

    pub async fn fetch_liked_count(&self) -> Result<u32, String> {
        if let Ok(val) = self.gql_post("fetchLibraryTracks", json!({ "offset": 0, "limit": 1 })).await {
            if let Some(c) = val.pointer("/data/me/library/tracks/totalCount").and_then(|v| v.as_u64()) {
                return Ok(c as u32);
            }
        }
        let val = self.rest_get("/me/tracks?limit=1").await?;
        Ok(val.get("total").and_then(|v| v.as_u64()).unwrap_or(0) as u32)
    }

    pub async fn fetch_liked_songs(&self) -> Result<Vec<SpotifyTrack>, String> {
        if let Ok(val) = self.gql_post("fetchLibraryTracks", json!({ "offset": 0, "limit": 100 })).await {
            if let Some(items) = val.pointer("/data/me/library/tracks/items").and_then(|v| v.as_array()) {
                let tracks: Vec<_> = items
                    .iter()
                    .filter_map(|e| {
                        let w = e.get("track")?;
                        parse_gql_track(w.get("data")?, w.get("_uri").and_then(|v| v.as_str()))
                    })
                    .collect();
                if !tracks.is_empty() { return Ok(tracks); }
            }
        }
        let val = self.rest_get("/me/tracks?limit=50&offset=0").await?;
        Ok(val
            .get("items")
            .and_then(|v| v.as_array())
            .map(|arr| arr.iter().filter_map(|e| parse_rest_track(e.get("track")?)).collect())
            .unwrap_or_default())
    }

    pub async fn fetch_playlist_tracks(&self, playlist_id: &str) -> Result<Vec<SpotifyTrack>, String> {
        let vars = json!({
            "uri": format!("spotify:playlist:{playlist_id}"),
            "offset": 0,
            "limit": 100,
            "enableWatchFeedEntrypoint": false
        });
        if let Ok(val) = self.gql_post("fetchPlaylist", vars).await {
            if let Some(items) = val.pointer("/data/playlistV2/content/items").and_then(|v| v.as_array()) {
                let tracks: Vec<_> = items
                    .iter()
                    .filter_map(|e| {
                        let w = e.get("itemV2")?;
                        parse_gql_track(w.get("data")?, w.get("_uri").and_then(|v| v.as_str()))
                    })
                    .collect();
                if !tracks.is_empty() { return Ok(tracks); }
            }
        }
        let val = self.rest_get(&format!("/playlists/{playlist_id}/tracks?limit=100")).await?;
        Ok(val
            .get("items")
            .and_then(|v| v.as_array())
            .map(|arr| arr.iter().filter_map(|e| parse_rest_track(e.get("track")?)).collect())
            .unwrap_or_default())
    }

    pub async fn match_to_youtube(&self, sp: &SpotifyTrack, yt: &InnerTubeClient) -> Option<Track> {
        if let Some(hit) = self.state.read().await.matched_cache.get(&sp.id).cloned() {
            return Some(hit);
        }
        let q = format!("{} {}", sp.title, sp.artists.first().map(String::as_str).unwrap_or(""));
        let res = yt.search(q.trim(), SearchScope::Songs).await.ok()?;
        let cands: Vec<Track> = res
            .sections
            .into_iter()
            .flat_map(|s| s.items)
            .filter_map(|it| match it { BrowseCardItem::Song(t) => Some(t), _ => None })
            .collect();
        let wanted_t = sp.title.to_lowercase();
        let wanted_a: Vec<String> = sp.artists.iter().map(|a| a.to_lowercase()).collect();

        let mut best = cands.into_iter().max_by_key(|c| {
            let mut score = 0i32;
            let ct = c.title.to_lowercase();
            let ca = c.artist_display().to_lowercase();
            if ct == wanted_t { score += 40; } else if ct.contains(&wanted_t) || wanted_t.contains(&ct) { score += 22; }
            if wanted_a.iter().any(|a| !a.is_empty() && (ca.contains(a) || a.contains(&ca))) { score += 30; }
            if sp.duration_seconds > 0 {
                if let Some(cd) = c.duration_seconds {
                    let diff = (cd as i32 - sp.duration_seconds as i32).abs();
                    if diff <= 3 { score += 25; } else if diff <= 10 { score += 15; } else if diff > 25 { score -= 12; }
                }
            }
            score
        })?;
        if best.thumbnail_url.is_none() { best.thumbnail_url = sp.artwork_url.clone(); }
        self.state.write().await.matched_cache.insert(sp.id.clone(), best.clone());
        Some(best)
    }

    async fn rest_get(&self, path: &str) -> Result<Value, String> {
        let token = self.state.read().await.access_token.clone().ok_or("Not connected to Spotify")?;
        let resp = self
            .http
            .get(format!("{REST_BASE}{path}"))
            .header("Authorization", format!("Bearer {token}"))
            .header("Accept", "application/json")
            .send()
            .await
            .map_err(|e| format!("Spotify network error: {e}"))?;
        let code = resp.status().as_u16();
        if code == 401 { return Err("Spotify token expired. Please reconnect.".into()); }
        if !(200..300).contains(&code) { return Err(format!("Spotify REST HTTP {code}")); }
        resp.json().await.map_err(|e| format!("Spotify JSON: {e}"))
    }

    async fn gql_post(&self, op: &str, vars: Value) -> Result<Value, String> {
        let (token, cid, hash) = {
            let st = self.state.read().await;
            let tok = st.access_token.clone().ok_or("Not connected to Spotify")?;
            let h = st.hashes.get(op).cloned().unwrap_or_default();
            (tok, st.client_id.clone(), h)
        };
        let ct = if !cid.is_empty() { self.get_client_token(&cid).await.ok() } else { None };
        let res = self.exec_gql(op, &hash, &token, &vars, ct.as_ref()).await;
        if let Err(ref msg) = res {
            if msg.contains("PersistedQueryNotFound") {
                self.refresh_hashes().await;
                let new_hash = self.state.read().await.hashes.get(op).cloned().unwrap_or(hash);
                return self.exec_gql(op, &new_hash, &token, &vars, ct.as_ref()).await;
            }
        }
        res
    }

    async fn exec_gql(&self, op: &str, hash: &str, token: &str, vars: &Value, ct: Option<&(String, String)>) -> Result<Value, String> {
        let payload = json!({
            "variables": vars,
            "operationName": op,
            "extensions": { "persistedQuery": { "version": 1, "sha256Hash": hash } }
        });
        let mut req = self
            .http
            .post(GQL_URL)
            .header("Authorization", format!("Bearer {token}"))
            .header("app-platform", "WebPlayer")
            .header("Origin", "https://open.spotify.com")
            .header("Referer", "https://open.spotify.com/");
        if let Some((ctok, ver)) = ct {
            req = req.header("client-token", ctok).header("spotify-app-version", ver);
        }
        let resp = req.json(&payload).send().await.map_err(|e| format!("Spotify GraphQL network: {e}"))?;
        let code = resp.status().as_u16();
        if code == 401 { return Err("Spotify token expired".into()); }
        if !(200..300).contains(&code) {
            let txt = resp.text().await.unwrap_or_default();
            return Err(format!("Spotify GraphQL HTTP {code}: {txt}"));
        }
        let val: Value = resp.json().await.map_err(|e| format!("Spotify JSON: {e}"))?;
        if let Some(errs) = val.get("errors").and_then(|v| v.as_array()) {
            if !errs.is_empty() {
                let m = errs[0].get("message").and_then(|v| v.as_str()).unwrap_or("GraphQL error");
                return Err(m.to_string());
            }
        }
        Ok(val)
    }

    async fn get_client_token(&self, cid: &str) -> Result<(String, String), String> {
        if let Some((tok, ver, exp)) = &self.state.read().await.client_token {
            if *exp > Instant::now() + Duration::from_secs(30) {
                return Ok((tok.clone(), ver.clone()));
            }
        }
        let html = self.http.get("https://open.spotify.com/").send().await.map_err(|e| e.to_string())?.text().await.unwrap_or_default();
        let mut ver = "1.3.17.858".to_string();
        if let Ok(re) = Regex::new(r#"<script[^>]*id="appServerConfig"[^>]*>([^<]+)</script>"#) {
            if let Some(cap) = re.captures(&html) {
                if let Ok(b) = base64::engine::general_purpose::STANDARD.decode(&cap[1]) {
                    if let Ok(v) = serde_json::from_slice::<Value>(&b) {
                        if let Some(cv) = v.get("clientVersion").and_then(|x| x.as_str()) { ver = cv.into(); }
                    }
                }
            }
        }
        let body = json!({
            "client_data": {
                "client_version": ver,
                "client_id": cid,
                "js_sdk_data": {
                    "device_brand": "unknown", "device_model": "unknown",
                    "os": "macos", "os_version": "26.0",
                    "device_id": self.visitor_id, "device_type": "computer"
                }
            }
        });
        let resp = self.http.post("https://clienttoken.spotify.com/v1/clienttoken").json(&body).send().await.map_err(|e| e.to_string())?;
        let val: Value = resp.json().await.map_err(|e| e.to_string())?;
        let tok = val.pointer("/granted_token/token").and_then(|v| v.as_str()).ok_or("No client token")?.to_string();
        let ttl = val.pointer("/granted_token/expires_after_seconds").and_then(|v| v.as_u64()).unwrap_or(3600);
        self.state.write().await.client_token = Some((tok.clone(), ver.clone(), Instant::now() + Duration::from_secs(ttl.saturating_sub(30))));
        Ok((tok, ver))
    }

    async fn refresh_hashes(&self) {
        let Ok(resp) = self.http.get("https://open.spotify.com/").send().await else { return };
        let Ok(html) = resp.text().await else { return };
        let Ok(re) = Regex::new(r"https://open\.spotifycdn\.com/cdn/build/web-player/web-player\.[a-f0-9]+\.js") else { return };
        let Some(m) = re.find(&html) else { return };
        let Ok(js_resp) = self.http.get(m.as_str()).send().await else { return };
        let Ok(script) = js_resp.text().await else { return };
        let mut st = self.state.write().await;
        let ops: Vec<String> = st.hashes.keys().cloned().collect();
        for op in ops {
            if let Ok(r) = Regex::new(&format!(r#"["']{}["']\s*,\s*["']query["']\s*,\s*["']([a-f0-9]{{64}})["']"#, regex::escape(&op))) {
                if let Some(cap) = r.captures(&script) {
                    st.hashes.insert(op, cap[1].to_string());
                }
            }
        }
    }
}

fn parse_gql_track(data: &Value, uri_override: Option<&str>) -> Option<SpotifyTrack> {
    let uri = uri_override.or_else(|| data.get("uri").and_then(|v| v.as_str())).unwrap_or("");
    let id = uri.rsplit(':').next().unwrap_or(uri).to_string();
    let title = data.get("name")?.as_str()?.to_string();
    if title.is_empty() { return None; }
    let artists: Vec<String> = data
        .pointer("/artists/items")
        .and_then(|v| v.as_array())
        .map(|arr| arr.iter().filter_map(|a| a.pointer("/profile/name").and_then(|v| v.as_str()).map(String::from)).collect())
        .unwrap_or_default();
    let album_name = data.pointer("/albumOfTrack/name").and_then(|v| v.as_str()).map(String::from);
    let art = best_img(data.pointer("/albumOfTrack/coverArt/sources"));
    let dur_ms = data
        .pointer("/duration/totalMilliseconds")
        .and_then(|v| v.as_u64())
        .or_else(|| data.get("durationMs").and_then(|v| v.as_u64()))
        .unwrap_or(0);
    Some(SpotifyTrack { id, title, artists, album_name, duration_seconds: (dur_ms / 1000) as u32, artwork_url: art })
}

fn parse_rest_track(obj: &Value) -> Option<SpotifyTrack> {
    let id = obj.get("id")?.as_str()?.to_string();
    let title = obj.get("name")?.as_str()?.to_string();
    let artists = obj
        .get("artists")
        .and_then(|v| v.as_array())
        .map(|arr| arr.iter().filter_map(|a| a.get("name").and_then(|v| v.as_str()).map(String::from)).collect())
        .unwrap_or_default();
    let album_name = obj.pointer("/album/name").and_then(|v| v.as_str()).map(String::from);
    let art = best_img(obj.pointer("/album/images"));
    let dur_ms = obj.get("duration_ms").and_then(|v| v.as_u64()).unwrap_or(0);
    Some(SpotifyTrack { id, title, artists, album_name, duration_seconds: (dur_ms / 1000) as u32, artwork_url: art })
}

fn best_img(sources: Option<&Value>) -> Option<String> {
    sources?
        .as_array()?
        .iter()
        .filter_map(|s| {
            let u = s.get("url")?.as_str()?;
            let w = s.get("width").and_then(|v| v.as_u64()).unwrap_or(0);
            Some((u.to_string(), w))
        })
        .max_by_key(|(_, w)| *w)
        .map(|(u, _)| u)
}

fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}
