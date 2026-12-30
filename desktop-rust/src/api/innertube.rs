use crate::models::*;
use reqwest::Client;
use serde_json::{json, Value};
use sha1::{Digest, Sha1};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::RwLock;

#[derive(Debug, Clone)]
#[allow(dead_code)]
pub struct ResolvedStream {
    pub video_id: String,
    pub url: String,
    pub mime_type: String,
    pub bitrate: u32,
    pub content_length: u64,
    pub quality_label: String,
    pub duration_seconds: Option<f64>,
    pub user_agent: String,
    pub expires_at: Instant,
}

#[derive(Clone, Copy)]
struct YtClientProfile {
    name: &'static str,
    version: &'static str,
    id: &'static str,
    user_agent: &'static str,
    host: &'static str,
    os_name: Option<&'static str>,
    os_version: Option<&'static str>,
    device_make: Option<&'static str>,
    device_model: Option<&'static str>,
    android_sdk: Option<&'static str>,
    login_supported: bool,
    is_embedded: bool,
}

const WEB_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:140.0) Gecko/20100101 Firefox/140.0";

const WEB_REMIX: YtClientProfile = YtClientProfile {
    name: "WEB_REMIX",
    version: "1.20260213.01.00",
    id: "67",
    user_agent: WEB_UA,
    host: "music.youtube.com",
    os_name: None,
    os_version: None,
    device_make: None,
    device_model: None,
    android_sdk: None,
    login_supported: true,
    is_embedded: false,
};

const STREAM_CHAIN: &[YtClientProfile] = &[
    // VISIONOS 0.1 with fresh visitorData streams full tracks (past 1.5 MB) with HTTP 206 and zero 403s
    YtClientProfile {
        name: "VISIONOS",
        version: "0.1",
        id: "101",
        user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
        host: "music.youtube.com",
        os_name: Some("visionOS"),
        os_version: Some("1.3.21O771"),
        device_make: Some("Apple"),
        device_model: Some("RealityDevice14,1"),
        android_sdk: None,
        login_supported: false,
        is_embedded: false,
    },
    YtClientProfile {
        name: "VISIONOS",
        version: "0.1",
        id: "101",
        user_agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
        host: "www.youtube.com",
        os_name: Some("visionOS"),
        os_version: Some("1.3.21O771"),
        device_make: Some("Apple"),
        device_model: Some("RealityDevice14,1"),
        android_sdk: None,
        login_supported: false,
        is_embedded: false,
    },
    YtClientProfile {
        name: "ANDROID_VR",
        version: "1.65.10",
        id: "28",
        user_agent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        host: "music.youtube.com",
        os_name: Some("Android"),
        os_version: Some("12L"),
        device_make: Some("Oculus"),
        device_model: Some("Quest 3"),
        android_sdk: Some("32"),
        login_supported: false,
        is_embedded: false,
    },
    YtClientProfile {
        name: "ANDROID_VR",
        version: "1.43.32",
        id: "28",
        user_agent: "com.google.android.apps.youtube.vr.oculus/1.43.32 (Linux; U; Android 12; en_US; Oculus Quest 3; Build/SQ3A.220605.009.A1; Cronet/107.0.5284.2)",
        host: "music.youtube.com",
        os_name: Some("Android"),
        os_version: Some("12"),
        device_make: Some("Oculus"),
        device_model: Some("Quest 3"),
        android_sdk: Some("32"),
        login_supported: false,
        is_embedded: false,
    },
    YtClientProfile {
        name: "ANDROID_VR",
        version: "1.61.48",
        id: "28",
        user_agent: "com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12; en_US; Oculus Quest 3; Build/SQ3A.220605.009.A1; Cronet/132.0.6808.3)",
        host: "www.youtube.com",
        os_name: Some("Android"),
        os_version: Some("12"),
        device_make: Some("Oculus"),
        device_model: Some("Quest 3"),
        android_sdk: Some("32"),
        login_supported: false,
        is_embedded: false,
    },
    YtClientProfile {
        name: "IOS",
        version: "21.03.1",
        id: "5",
        user_agent: "com.google.ios.youtube/21.03.1 (iPhone16,2; U; CPU iOS 18_2 like Mac OS X;)",
        host: "music.youtube.com",
        os_name: Some("iOS"),
        os_version: Some("18.2.22C152"),
        device_make: Some("Apple"),
        device_model: Some("iPhone16,2"),
        android_sdk: None,
        login_supported: false,
        is_embedded: false,
    },
    YtClientProfile {
        name: "IOS",
        version: "21.03.3",
        id: "5",
        user_agent: "com.google.ios.youtube/21.03.3 (iPad7,6; U; CPU iPadOS 17_7_10 like Mac OS X; en-US)",
        host: "music.youtube.com",
        os_name: Some("iPadOS"),
        os_version: Some("17.7.10.21H450"),
        device_make: Some("Apple"),
        device_model: Some("iPad7,6"),
        android_sdk: None,
        login_supported: false,
        is_embedded: false,
    },
    YtClientProfile {
        name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
        version: "2.0",
        id: "85",
        user_agent: "Mozilla/5.0 (PlayStation; PlayStation 4/12.02) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.4 Safari/605.1.15",
        host: "www.youtube.com",
        os_name: None,
        os_version: None,
        device_make: None,
        device_model: None,
        android_sdk: None,
        login_supported: true,
        is_embedded: true,
    },
];

#[derive(Default)]
struct SessionState {
    cookie: Option<String>,
    visitor_data: Option<String>,
    data_sync_id: Option<String>,
    country_code: String,
    stream_cache: HashMap<String, ResolvedStream>,
}

#[derive(Clone)]
pub struct InnerTubeClient {
    http: Client,
    state: Arc<RwLock<SessionState>>,
}

impl InnerTubeClient {
    pub fn new() -> Self {
        let http = Client::builder()
            .timeout(Duration::from_secs(18))
            .connect_timeout(Duration::from_secs(10))
            .pool_max_idle_per_host(12)
            .build()
            .expect("reqwest client");
        Self {
            http,
            state: Arc::new(RwLock::new(SessionState {
                country_code: "US".into(),
                ..Default::default()
            })),
        }
    }

    pub fn http_client(&self) -> Client {
        self.http.clone()
    }

    pub async fn configure_session(
        &self,
        cookie: Option<String>,
        visitor_data: Option<String>,
        data_sync_id: Option<String>,
        country_code: String,
    ) {
        let mut st = self.state.write().await;
        st.cookie = cookie
            .map(|c| sanitize_cookie_string(&c))
            .filter(|c| !c.is_empty());
        st.visitor_data = visitor_data.filter(|v| !v.is_empty());
        st.data_sync_id = data_sync_id.filter(|v| !v.is_empty());
        st.country_code = if country_code.is_empty() { "US".into() } else { country_code };
        st.stream_cache.clear();
    }

    fn build_context(
        client: YtClientProfile,
        st: &SessionState,
        embed_vid: Option<&str>,
    ) -> Value {
        let mut c = json!({
            "clientName": client.name,
            "clientVersion": client.version,
            "gl": st.country_code,
            "hl": "en"
        });
        if let Some(m) = c.as_object_mut() {
            if let Some(v) = client.os_name { m.insert("osName".into(), json!(v)); }
            if let Some(v) = client.os_version { m.insert("osVersion".into(), json!(v)); }
            if let Some(v) = client.device_make { m.insert("deviceMake".into(), json!(v)); }
            if let Some(v) = client.device_model { m.insert("deviceModel".into(), json!(v)); }
            if let Some(v) = client.android_sdk { m.insert("androidSdkVersion".into(), json!(v)); }
            if let Some(vd) = &st.visitor_data { m.insert("visitorData".into(), json!(vd)); }
        }
        let mut ctx = json!({ "client": c });
        if client.login_supported {
            if let Some(dsid) = &st.data_sync_id {
                let clean = dsid.split("||").next().unwrap_or(dsid);
                ctx["user"] = json!({ "onBehalfOfUser": clean });
            }
        }
        if client.is_embedded {
            if let Some(vid) = embed_vid {
                ctx["thirdParty"] = json!({ "embedUrl": format!("https://www.youtube.com/watch?v={vid}") });
            }
        }
        ctx
    }

    async fn post(
        &self,
        endpoint: &str,
        client: YtClientProfile,
        mut body: Value,
        continuation: Option<&str>,
        send_auth: bool,
    ) -> Result<Value, String> {
        let url = match continuation {
            Some(c) if !c.is_empty() => format!(
                "https://{}/youtubei/v1/{}?prettyPrint=false&continuation={}&ctoken={}",
                client.host, endpoint, c, c
            ),
            _ => format!("https://{}/youtubei/v1/{}?prettyPrint=false", client.host, endpoint),
        };

        let (cookie_opt, vd_opt) = {
            let st = self.state.read().await;
            (st.cookie.clone(), st.visitor_data.clone())
        };

        let mut req = self
            .http
            .post(&url)
            .header("Content-Type", "application/json")
            .header("X-Goog-Api-Format-Version", "1")
            .header("X-YouTube-Client-Name", client.id)
            .header("X-YouTube-Client-Version", client.version)
            .header("X-Origin", format!("https://{}", client.host))
            .header("Referer", format!("https://{}/", client.host))
            .header("User-Agent", client.user_agent);

        if let Some(vd) = &vd_opt {
            req = req.header("X-Goog-Visitor-Id", vd);
        }

        let used_auth = send_auth && client.login_supported && cookie_opt.is_some();
        if used_auth {
            if let Some(cookie) = &cookie_opt {
                req = req.header("Cookie", cookie).header("X-Goog-AuthUser", "0");
                let origin = format!("https://{}", client.host);
                if let Some(auth) = sapisidhash_header(cookie, &origin) {
                    req = req.header("Authorization", auth);
                }
            }
        }

        let resp = req
            .json(&body)
            .send()
            .await
            .map_err(|e| format!("Network error: {e}"))?;

        let status = resp.status().as_u16();
        if status == 401 && used_auth {
            // Automatic guest retry if session expired
            if let Some(ctx) = body.get_mut("context").and_then(|v| v.as_object_mut()) {
                ctx.remove("user");
            }
            return Box::pin(self.post(endpoint, client, body, continuation, false)).await;
        }
        if !(200..300).contains(&status) {
            return Err(format!("YouTube Music HTTP {status}"));
        }
        let val: Value = resp.json().await.map_err(|e| format!("JSON error: {e}"))?;
        if vd_opt.is_none() {
            if let Some(vd) = val.pointer("/responseContext/visitorData").and_then(|v| v.as_str()) {
                self.state.write().await.visitor_data = Some(vd.to_string());
            }
        }
        Ok(val)
    }

    async fn browse_raw(
        &self,
        browse_id: Option<&str>,
        params: Option<&str>,
        continuation: Option<&str>,
    ) -> Result<Value, String> {
        let ctx = {
            let st = self.state.read().await;
            Self::build_context(WEB_REMIX, &st, None)
        };
        let mut body = json!({ "context": ctx });
        if let Some(bid) = browse_id { body["browseId"] = json!(bid); }
        if let Some(p) = params { body["params"] = json!(p); }
        self.post("browse", WEB_REMIX, body, continuation, true).await
    }

    // MARK: - Home, Explore, Charts, Browse

    pub async fn fetch_home(&self, params: Option<&str>, continuation: Option<&str>) -> Result<HomeFeed, String> {
        let json = self
            .browse_raw(
                if continuation.is_none() { Some("FEmusic_home") } else { None },
                params,
                continuation,
            )
            .await?;

        if continuation.is_some() {
            let slc = json.pointer("/continuationContents/sectionListContinuation");
            let cont = slc.and_then(|v| continuation_token(v.get("continuations")));
            let sections = slc
                .and_then(|v| v.get("contents"))
                .and_then(|v| v.as_array())
                .map(|arr| arr.iter().filter_map(|e| parse_section(e).0).collect())
                .unwrap_or_default();
            return Ok(HomeFeed { chips: vec![], sections, continuation: cont });
        }

        let slr = json.pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer");
        let chips: Vec<HomeChip> = slr
            .and_then(|v| v.pointer("/header/chipCloudRenderer/chips"))
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|e| {
                        let cr = e.get("chipCloudChipRenderer")?;
                        let title = runs_text(cr.get("text"))?;
                        let params = cr
                            .pointer("/navigationEndpoint/browseEndpoint/params")
                            .and_then(|v| v.as_str())
                            .map(String::from);
                        let is_selected = cr.get("isSelected").and_then(|v| v.as_bool()).unwrap_or(false);
                        Some(HomeChip { title, params, is_selected })
                    })
                    .collect()
            })
            .unwrap_or_default();

        let mut sections: Vec<HomeSection> = slr
            .and_then(|v| v.get("contents"))
            .and_then(|v| v.as_array())
            .map(|arr| arr.iter().filter_map(|e| parse_section(e).0).collect())
            .unwrap_or_default();

        let mut next_cont = slr.and_then(|v| continuation_token(v.get("continuations")));

        // Auto-fetch 1 continuation if initial feed is short so Home feels rich immediately
        if sections.len() < 4 {
            if let Some(tok) = next_cont.clone() {
                if let Ok(more) = Box::pin(self.fetch_home(None, Some(&tok))).await {
                    sections.extend(more.sections);
                    next_cont = more.continuation;
                }
            }
        }

        Ok(HomeFeed { chips, sections, continuation: next_cont })
    }

    pub async fn fetch_explore(&self) -> Result<ExploreFeed, String> {
        let json = self.browse_raw(Some("FEmusic_explore"), None, None).await?;
        let slr = json.pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer");
        let mut sections = Vec::new();
        let mut moods = Vec::new();
        if let Some(arr) = slr.and_then(|v| v.get("contents")).and_then(|v| v.as_array()) {
            for e in arr {
                let (sec, m) = parse_section(e);
                if let Some(s) = sec { sections.push(s); }
                moods.extend(m);
            }
        }
        Ok(ExploreFeed { sections, moods })
    }

    pub async fn fetch_charts(&self) -> Result<Vec<HomeSection>, String> {
        let json = self.browse_raw(Some("FEmusic_charts"), None, None).await?;
        let slr = json.pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer");
        Ok(slr
            .and_then(|v| v.get("contents"))
            .and_then(|v| v.as_array())
            .map(|arr| arr.iter().filter_map(|e| parse_section(e).0).collect())
            .unwrap_or_default())
    }

    pub async fn fetch_browse(&self, browse_id: &str, params: Option<&str>) -> Result<(String, Vec<HomeSection>), String> {
        let json = self.browse_raw(Some(browse_id), params, None).await?;
        let title = runs_text(json.pointer("/header/musicHeaderRenderer/title")).unwrap_or_else(|| "Browse".into());
        let slr = json.pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer");
        let sections = slr
            .and_then(|v| v.get("contents"))
            .and_then(|v| v.as_array())
            .map(|arr| arr.iter().filter_map(|e| parse_section(e).0).collect())
            .unwrap_or_default();
        Ok((title, sections))
    }

    // MARK: - Search

    pub async fn search(&self, query: &str, scope: SearchScope) -> Result<SearchResults, String> {
        let ctx = {
            let st = self.state.read().await;
            Self::build_context(WEB_REMIX, &st, None)
        };
        let mut body = json!({ "context": ctx, "query": query });
        if let Some(p) = scope.params() { body["params"] = json!(p); }
        let json = self.post("search", WEB_REMIX, body, None, true).await?;
        let contents = json
            .pointer("/contents/tabbedSearchResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let mut top_result = None;
        let mut top_sub_items = Vec::new();
        let mut sections = Vec::new();
        let mut loose = Vec::new();

        for entry in &contents {
            if let Some(card) = entry.get("musicCardShelfRenderer") {
                let (top, subs) = parse_card_shelf(card);
                top_result = top;
                top_sub_items = subs;
            } else if let Some(item_sec) = entry.get("itemSectionRenderer") {
                if let Some(subs) = item_sec.get("contents").and_then(|v| v.as_array()) {
                    for sub in subs {
                        if let Some(resp) = sub.get("musicResponsiveListItemRenderer") {
                            if let Some(it) = parse_responsive_item(resp, None, &[], None) {
                                loose.push(it);
                            }
                        } else if let (Some(sec), _) = parse_section(sub) {
                            sections.push(sec);
                        }
                    }
                }
            } else if let (Some(sec), _) = parse_section(entry) {
                sections.push(sec);
            }
        }

        if !loose.is_empty() {
            let songs: Vec<_> = loose.iter().filter(|x| matches!(x, BrowseCardItem::Song(_))).cloned().collect();
            let artists: Vec<_> = loose.iter().filter(|x| matches!(x, BrowseCardItem::Artist(_))).cloned().collect();
            let albums: Vec<_> = loose.iter().filter(|x| matches!(x, BrowseCardItem::Album(_))).cloned().collect();
            let playlists: Vec<_> = loose.iter().filter(|x| matches!(x, BrowseCardItem::Playlist(_))).cloned().collect();
            if !songs.is_empty() { sections.push(HomeSection { title: "Songs".into(), strapline: None, items: songs, is_quick_picks: true }); }
            if !artists.is_empty() { sections.push(HomeSection { title: "Artists".into(), strapline: None, items: artists, is_quick_picks: false }); }
            if !albums.is_empty() { sections.push(HomeSection { title: "Albums".into(), strapline: None, items: albums, is_quick_picks: false }); }
            if !playlists.is_empty() { sections.push(HomeSection { title: "Playlists".into(), strapline: None, items: playlists, is_quick_picks: false }); }
        }

        Ok(SearchResults { top_result, top_sub_items, sections })
    }

    // MARK: - Album, Playlist, Artist Detail

    pub async fn fetch_album(&self, browse_id: &str) -> Result<AlbumDetail, String> {
        let json = self.browse_raw(Some(browse_id), None, None).await?;
        let header = json
            .pointer("/contents/twoColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents/0/musicResponsiveHeaderRenderer")
            .or_else(|| json.pointer("/header/musicDetailHeaderRenderer"))
            .or_else(|| json.pointer("/header/musicResponsiveHeaderRenderer"));

        let title = header.and_then(|h| runs_text(h.get("title"))).unwrap_or_else(|| "Album".into());
        let thumb = header.and_then(|h| best_thumbnail(h.get("thumbnail")));
        let subtitle = header.and_then(|h| runs_text(h.get("subtitle"))).unwrap_or_default();
        let second_sub = header.and_then(|h| runs_text(h.get("secondSubtitle"))).unwrap_or_default();
        let full_sub = [subtitle, second_sub].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" • ");
        let desc = header.and_then(|h| runs_text(h.pointer("/description/musicDescriptionShelfRenderer/description")));

        let mut artists = Vec::new();
        if let Some(h) = header {
            for r in runs_list(h.get("straplineTextOne")).into_iter().chain(runs_list(h.get("subtitle"))) {
                if let Some((bid, pt)) = browse_endpoint(r.get("navigationEndpoint")) {
                    if pt.as_deref() == Some("MUSIC_PAGE_TYPE_ARTIST") || bid.starts_with("UC") {
                        if let Some(name) = r.get("text").and_then(|v| v.as_str()) {
                            if !artists.iter().any(|a: &ArtistRef| a.name == name) {
                                artists.push(ArtistRef { name: name.into(), browse_id: Some(bid) });
                            }
                        }
                    }
                }
            }
            if artists.is_empty() {
                if let Some(s) = runs_text(h.get("straplineTextOne")) {
                    artists.push(ArtistRef { name: s, browse_id: None });
                }
            }
        }

        let album_ref = AlbumRef { name: title.clone(), browse_id: browse_id.into() };
        let album_item = AlbumItem {
            browse_id: browse_id.into(),
            title,
            artists: artists.clone(),
            year: None,
            thumbnail_url: thumb.clone(),
            is_explicit: false,
        };

        let sec_contents = json
            .pointer("/contents/twoColumnBrowseResultsRenderer/secondaryContents/sectionListRenderer/contents")
            .or_else(|| json.pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let mut tracks = Vec::new();
        let mut related = Vec::new();
        for entry in &sec_contents {
            if let Some(shelf) = entry.get("musicShelfRenderer") {
                if let Some(rows) = shelf.get("contents").and_then(|v| v.as_array()) {
                    for row in rows {
                        if let Some(resp) = row.get("musicResponsiveListItemRenderer") {
                            if let Some(BrowseCardItem::Song(t)) = parse_responsive_item(resp, Some(&album_ref), &artists, thumb.as_deref()) {
                                tracks.push(t);
                            }
                        }
                    }
                }
            } else if let (Some(sec), _) = parse_section(entry) {
                related.push(sec);
            }
        }

        Ok(AlbumDetail { album: album_item, subtitle: full_sub, description: desc, tracks, related })
    }

    pub async fn fetch_playlist(&self, browse_id: &str) -> Result<PlaylistDetail, String> {
        let norm = if browse_id.starts_with("VL") || browse_id.starts_with("FE") {
            browse_id.to_string()
        } else {
            format!("VL{browse_id}")
        };
        let json = self.browse_raw(Some(&norm), None, None).await?;
        let header = json
            .pointer("/contents/twoColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents/0/musicResponsiveHeaderRenderer")
            .or_else(|| json.pointer("/contents/twoColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents/0/musicEditablePlaylistDetailHeaderRenderer/header/musicResponsiveHeaderRenderer"))
            .or_else(|| json.pointer("/header/musicDetailHeaderRenderer"));

        let title = header.and_then(|h| runs_text(h.get("title"))).unwrap_or_else(|| "Playlist".into());
        let thumb = header.and_then(|h| best_thumbnail(h.get("thumbnail")));
        let author = header.and_then(|h| runs_text(h.get("straplineTextOne")).or_else(|| runs_text(h.get("subtitle"))));
        let second_sub = header.and_then(|h| runs_text(h.get("secondSubtitle"))).unwrap_or_default();
        let subtitle = [author.clone().unwrap_or_default(), second_sub.clone()]
            .into_iter()
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" • ");
        let desc = header.and_then(|h| runs_text(h.pointer("/description/musicDescriptionShelfRenderer/description")));

        let sec_contents = json
            .pointer("/contents/twoColumnBrowseResultsRenderer/secondaryContents/sectionListRenderer/contents")
            .or_else(|| json.pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents"))
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let mut tracks = Vec::new();
        for entry in &sec_contents {
            let shelf = entry.get("musicPlaylistShelfRenderer").or_else(|| entry.get("musicShelfRenderer"));
            if let Some(rows) = shelf.and_then(|s| s.get("contents")).and_then(|v| v.as_array()) {
                for row in rows {
                    if let Some(resp) = row.get("musicResponsiveListItemRenderer") {
                        if let Some(BrowseCardItem::Song(t)) = parse_responsive_item(resp, None, &[], None) {
                            tracks.push(t);
                        }
                    }
                }
            }
        }

        let pid = norm.strip_prefix("VL").unwrap_or(&norm).to_string();
        let item = PlaylistItem {
            browse_id: norm,
            playlist_id: pid,
            title,
            author,
            song_count_text: if second_sub.is_empty() { Some(format!("{} songs", tracks.len())) } else { Some(second_sub) },
            thumbnail_url: thumb.or_else(|| tracks.first().and_then(|t| t.thumbnail_url.clone())),
        };
        Ok(PlaylistDetail { playlist: item, subtitle, description: desc, tracks })
    }

    pub async fn fetch_artist(&self, browse_id: &str) -> Result<ArtistDetail, String> {
        let json = self.browse_raw(Some(browse_id), None, None).await?;
        let hdr = json
            .pointer("/header/musicImmersiveHeaderRenderer")
            .or_else(|| json.pointer("/header/musicVisualHeaderRenderer"))
            .or_else(|| json.pointer("/header/musicHeaderRenderer"));

        let name = hdr.and_then(|h| runs_text(h.get("title"))).unwrap_or_else(|| "Artist".into());
        let mut desc = hdr.and_then(|h| runs_text(h.get("description")));
        let thumb = hdr.and_then(|h| best_thumbnail(h.get("thumbnail")));
        let subs = hdr.and_then(|h| {
            runs_text(h.pointer("/subscriptionButton/subscribeButtonRenderer/subscriberCountText"))
                .or_else(|| runs_text(h.pointer("/subscriptionButton/subscribeButtonRenderer/longSubscriberCountText")))
        });

        let contents = json
            .pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let default_artist = vec![ArtistRef { name: name.clone(), browse_id: Some(browse_id.into()) }];
        let mut top_songs = Vec::new();
        let mut sections = Vec::new();

        for entry in &contents {
            if let Some(shelf) = entry.get("musicShelfRenderer") {
                if top_songs.is_empty() {
                    if let Some(rows) = shelf.get("contents").and_then(|v| v.as_array()) {
                        for row in rows {
                            if let Some(resp) = row.get("musicResponsiveListItemRenderer") {
                                if let Some(BrowseCardItem::Song(t)) = parse_responsive_item(resp, None, &default_artist, None) {
                                    top_songs.push(t);
                                }
                            }
                        }
                    }
                }
            } else if let Some(ds) = entry.get("musicDescriptionShelfRenderer") {
                if desc.is_none() { desc = runs_text(ds.get("description")); }
            } else if let (Some(sec), _) = parse_section(entry) {
                sections.push(sec);
            }
        }

        let artist_item = ArtistItem {
            browse_id: browse_id.into(),
            name,
            subtitle: subs.clone(),
            thumbnail_url: thumb.clone(),
        };
        Ok(ArtistDetail {
            artist: artist_item,
            banner_url: thumb.as_deref().map(|u| upgrade_artwork_url(u, 1080)),
            description: desc,
            subscriber_count: subs,
            top_songs,
            sections,
        })
    }

    // MARK: - Watch Next (Ad-Free Infinite Radio + Native Lyrics BrowseId)

    pub async fn fetch_watch_next(&self, video_id: &str) -> Result<(Vec<Track>, Option<String>), String> {
        let ctx = {
            let st = self.state.read().await;
            Self::build_context(WEB_REMIX, &st, None)
        };
        let body = json!({
            "context": ctx,
            "videoId": video_id,
            "playlistId": format!("RDAMVM{video_id}"),
            "isAudioOnly": true,
            "enablePersistentPlaylistPanel": true
        });
        let json = self.post("next", WEB_REMIX, body, None, true).await?;
        let tabs = json
            .pointer("/contents/singleColumnMusicWatchNextResultsRenderer/tabbedRenderer/watchNextTabbedResultsRenderer/tabs")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();

        let mut tracks = Vec::new();
        let mut lyrics_id = None;

        for tab_entry in &tabs {
            let Some(tab) = tab_entry.get("tabRenderer") else { continue };
            if let Some(bid) = tab.pointer("/endpoint/browseEndpoint/browseId").and_then(|v| v.as_str()) {
                if bid.starts_with("MPLYt_") {
                    lyrics_id = Some(bid.to_string());
                }
            }
            if let Some(items) = tab.pointer("/content/musicQueueRenderer/content/playlistPanelRenderer/contents").and_then(|v| v.as_array()) {
                for item in items {
                    let vr = item
                        .get("playlistPanelVideoRenderer")
                        .or_else(|| item.pointer("/playlistPanelVideoWrapperRenderer/primaryRenderer/playlistPanelVideoRenderer"));
                    if let Some(vr) = vr {
                        if let Some(t) = parse_panel_video(vr) {
                            tracks.push(t);
                        }
                    }
                }
            }
        }
        Ok((tracks, lyrics_id))
    }

    pub async fn fetch_youtube_lyrics(&self, video_id: &str) -> Option<String> {
        let (_, lyrics_id) = self.fetch_watch_next(video_id).await.ok()?;
        let bid = lyrics_id?;
        let json = self.browse_raw(Some(&bid), None, None).await.ok()?;
        let contents = json
            .pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents")
            .and_then(|v| v.as_array())?;
        for e in contents {
            if let Some(t) = runs_text(e.pointer("/musicDescriptionShelfRenderer/description")) {
                if !t.is_empty() { return Some(t); }
            }
        }
        None
    }

    // MARK: - Authenticated YouTube Music Profile & Sync

    pub async fn fetch_account_profile(&self) -> Result<(String, Option<String>, Option<String>), String> {
        let ctx = {
            let st = self.state.read().await;
            Self::build_context(WEB_REMIX, &st, None)
        };
        let json = self.post("account/account_menu", WEB_REMIX, json!({ "context": ctx }), None, true).await?;
        if let Some(actions) = json.get("actions").and_then(|v| v.as_array()) {
            for act in actions {
                if let Some(hdr) = act.pointer("/openPopupAction/popup/multiPageMenuRenderer/header/activeAccountHeaderRenderer") {
                    let name = runs_text(hdr.get("accountName")).unwrap_or_else(|| "YouTube Music".into());
                    let handle = runs_text(hdr.get("channelHandle")).or_else(|| runs_text(hdr.get("email")));
                    let avatar = best_thumbnail(hdr.get("accountPhoto"));
                    return Ok((name, handle, avatar));
                }
            }
        }
        Ok(("YouTube Music".into(), None, None))
    }

    pub async fn fetch_library_playlists(&self) -> Result<Vec<PlaylistItem>, String> {
        let json = self.browse_raw(Some("FEmusic_liked_playlists"), None, None).await?;
        let contents = json
            .pointer("/contents/singleColumnBrowseResultsRenderer/tabs/0/tabRenderer/content/sectionListRenderer/contents")
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default();
        let mut playlists = Vec::new();
        for entry in &contents {
            if let (Some(sec), _) = parse_section(entry) {
                for it in sec.items {
                    if let BrowseCardItem::Playlist(p) = it { playlists.push(p); }
                }
            }
        }
        Ok(playlists)
    }

    pub async fn like_track(&self, video_id: &str, like: bool) {
        let ctx = {
            let st = self.state.read().await;
            if st.cookie.is_none() { return; }
            Self::build_context(WEB_REMIX, &st, None)
        };
        let ep = if like { "like/like" } else { "like/removelike" };
        let _ = self.post(ep, WEB_REMIX, json!({ "context": ctx, "target": { "videoId": video_id } }), None, true).await;
    }

    // MARK: - Ad-Free Multi-Client Stream Resolver (Bounded Range Probed Past 1.5MB Window)

    async fn ensure_visitor_data(&self) {
        if self.state.read().await.visitor_data.is_some() {
            return;
        }
        let body = json!({
            "context": {
                "client": {
                    "clientName": WEB_REMIX.name,
                    "clientVersion": WEB_REMIX.version,
                    "gl": "US",
                    "hl": "en"
                }
            }
        });
        if let Ok(resp) = self
            .http
            .post("https://music.youtube.com/youtubei/v1/visitor_id?prettyPrint=false")
            .header("User-Agent", WEB_UA)
            .header("Content-Type", "application/json")
            .json(&body)
            .send()
            .await
        {
            if let Ok(json) = resp.json::<Value>().await {
                if let Some(vd) = json.pointer("/responseContext/visitorData").and_then(|v| v.as_str()) {
                    if !vd.is_empty() {
                        self.state.write().await.visitor_data = Some(vd.to_string());
                    }
                }
            }
        }
    }

    pub async fn resolve_audio_stream(&self, video_id: &str, quality: AudioQuality) -> Result<ResolvedStream, String> {
        {
            let st = self.state.read().await;
            if let Some(cached) = st.stream_cache.get(video_id) {
                if cached.expires_at > Instant::now() + Duration::from_secs(120) {
                    return Ok(cached.clone());
                }
            }
        }

        self.ensure_visitor_data().await;
        let mut last_err = "No playable audio stream found.".to_string();

        for &client in STREAM_CHAIN {
            let ctx = {
                let st = self.state.read().await;
                Self::build_context(client, &st, Some(video_id))
            };
            let body = json!({
                "context": ctx,
                "videoId": video_id,
                "contentCheckOk": true,
                "racyCheckOk": true
            });
            let json = match self.post("player", client, body, None, client.login_supported).await {
                Ok(v) => v,
                Err(e) => { last_err = e; continue; }
            };

            let status = json.pointer("/playabilityStatus/status").and_then(|v| v.as_str()).unwrap_or("");
            if status != "OK" {
                last_err = json.pointer("/playabilityStatus/reason").and_then(|v| v.as_str()).unwrap_or(status).to_string();
                continue;
            }

            let Some(sd) = json.get("streamingData") else { continue };
            let expires_sec = sd.get("expiresInSeconds").and_then(|v| v.as_str()).and_then(|s| s.parse::<u64>().ok()).unwrap_or(21600);
            let detail_dur = json.pointer("/videoDetails/lengthSeconds").and_then(|v| v.as_str()).and_then(|s| s.parse::<f64>().ok());

            let adaptive = sd.get("adaptiveFormats").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            // Pure-Rust Symphonia decodes audio/mp4 (AAC mp4a.40.2) cleanly with instant seeking!
            let mut mp4_audio: Vec<&Value> = adaptive
                .iter()
                .filter(|f| {
                    let mime = f.get("mimeType").and_then(|v| v.as_str()).unwrap_or("");
                    let url = f.get("url").and_then(|v| v.as_str()).unwrap_or("");
                    mime.starts_with("audio/mp4") && !url.is_empty()
                })
                .collect();

            match quality {
                AudioQuality::Low => mp4_audio.sort_by_key(|f| f.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(0)),
                AudioQuality::Auto | AudioQuality::High => {
                    mp4_audio.sort_by_key(|f| std::cmp::Reverse(f.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(0)));
                }
            }

            for fmt in mp4_audio {
                let Some(url) = fmt.get("url").and_then(|v| v.as_str()) else { continue };
                let fmt_len = fmt.get("contentLength").and_then(|v| v.as_str()).and_then(|s| s.parse::<u64>().ok()).unwrap_or(0);
                if let Some(probed_len) = self.probe_stream_url(url, client.user_agent, fmt_len).await {
                    let bitrate = fmt.get("bitrate").and_then(|v| v.as_u64()).unwrap_or(128000) as u32;
                    let mime = fmt.get("mimeType").and_then(|v| v.as_str()).unwrap_or("audio/mp4").to_string();
                    let content_length = if fmt_len > 0 { fmt_len } else { probed_len };
                    if content_length == 0 { continue; }
                    let approx_ms = fmt.get("approxDurationMs").and_then(|v| v.as_str()).and_then(|s| s.parse::<f64>().ok());
                    let dur = detail_dur.or_else(|| approx_ms.map(|ms| ms / 1000.0));
                    let kbps = (bitrate / 1000).max(48);
                    let label = if kbps >= 220 {
                        "AAC 256k".into()
                    } else if kbps >= 100 {
                        "AAC 128k".into()
                    } else {
                        format!("HE-AAC {kbps}k")
                    };

                    let resolved = ResolvedStream {
                        video_id: video_id.to_string(),
                        url: url.to_string(),
                        mime_type: mime,
                        bitrate,
                        content_length,
                        quality_label: label,
                        duration_seconds: dur,
                        user_agent: client.user_agent.to_string(),
                        expires_at: Instant::now() + Duration::from_secs(expires_sec.saturating_sub(300)),
                    };
                    self.state.write().await.stream_cache.insert(video_id.to_string(), resolved.clone());
                    return Ok(resolved);
                }
            }
        }

        Err(last_err)
    }

    /// Probes real audio bytes PAST YouTube's 1.5 MB initial authorization window (ported from Convx AudioStreamProbe.kt)
    async fn probe_stream_url(&self, url: &str, ua: &str, known_len: u64) -> Option<u64> {
        let probe_offset: u64 = 1_572_864;
        let start = if known_len > 16_384 {
            probe_offset.min(known_len - 16_384)
        } else {
            0
        };
        let end = if known_len > 0 {
            (start + 65_535).min(known_len - 1)
        } else {
            start + 65_535
        };
        let range = format!("bytes={start}-{end}");
        let resp = self
            .http
            .get(url)
            .header("Range", &range)
            .header("User-Agent", ua)
            .header("Accept-Encoding", "identity")
            .timeout(Duration::from_secs(6))
            .send()
            .await
            .ok()?;
        let code = resp.status().as_u16();
        if code != 206 && code != 200 {
            return None;
        }
        let total = resp
            .headers()
            .get("content-range")
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.rsplit('/').next())
            .and_then(|n| n.parse::<u64>().ok())
            .or_else(|| resp.content_length())
            .unwrap_or(0);
        let bytes = resp.bytes().await.ok()?;
        if bytes.is_empty() { return None; }
        Some(total)
    }

    pub async fn invalidate_stream(&self, video_id: &str) {
        self.state.write().await.stream_cache.remove(video_id);
    }
}

// MARK: - Auth Cookie Helpers

pub fn sanitize_cookie_string(raw: &str) -> String {
    let mut keys = Vec::new();
    let mut map = HashMap::new();
    for part in raw.split(';') {
        let trimmed = part.trim();
        if let Some((k, v)) = trimmed.split_once('=') {
            let key = k.trim();
            let val = v.trim();
            if !key.is_empty() {
                if !map.contains_key(key) {
                    keys.push(key.to_string());
                }
                map.insert(key.to_string(), val.to_string());
            }
        }
    }
    keys.into_iter()
        .filter_map(|k| map.get(&k).map(|v| format!("{k}={v}")))
        .collect::<Vec<_>>()
        .join("; ")
}

fn sapisidhash_header(cookie: &str, origin: &str) -> Option<String> {
    let mut map = HashMap::new();
    for part in cookie.split(';') {
        if let Some((k, v)) = part.trim().split_once('=') {
            map.insert(k.trim(), v.trim());
        }
    }
    let session = map
        .get("SAPISID")
        .or_else(|| map.get("__Secure-3PAPISID"))
        .or_else(|| map.get("__Secure-1PAPISID"))
        .copied()?;
    if session.is_empty() { return None; }
    let epoch = SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_secs();
    let mut hasher = Sha1::new();
    hasher.update(format!("{epoch} {session} {origin}").as_bytes());
    let digest = hasher.finalize();
    let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
    Some(format!("SAPISIDHASH {epoch}_{hex}"))
}

// MARK: - InnerTube JSON Parsers

fn runs_text(val: Option<&Value>) -> Option<String> {
    let obj = val?.as_object()?;
    if let Some(s) = obj.get("simpleText").and_then(|v| v.as_str()) {
        if !s.is_empty() { return Some(s.to_string()); }
    }
    let runs = obj.get("runs")?.as_array()?;
    let joined: String = runs.iter().filter_map(|r| r.get("text").and_then(|v| v.as_str())).collect();
    if joined.is_empty() { None } else { Some(joined) }
}

fn runs_list(val: Option<&Value>) -> Vec<&Value> {
    val.and_then(|v| v.get("runs"))
        .and_then(|v| v.as_array())
        .map(|a| a.iter().collect())
        .unwrap_or_default()
}

fn best_thumbnail(val: Option<&Value>) -> Option<String> {
    let d = val?.as_object()?;
    if let Some(arr) = d.get("thumbnails").and_then(|v| v.as_array()) {
        return arr.iter().rev().find_map(|t| t.get("url").and_then(|u| u.as_str()).map(String::from));
    }
    for key in ["musicThumbnailRenderer", "croppedSquareThumbnailRenderer", "thumbnail"] {
        if let Some(nested) = d.get(key) {
            if let Some(found) = best_thumbnail(Some(nested)) { return Some(found); }
        }
    }
    None
}

fn parse_duration_sec(text: &str) -> Option<u32> {
    let parts: Vec<u32> = text.trim().split(':').filter_map(|p| p.parse().ok()).collect();
    match parts.as_slice() {
        [m, s] => Some(m * 60 + s),
        [h, m, s] => Some(h * 3600 + m * 60 + s),
        _ => None,
    }
}

fn is_explicit(badges: Option<&Value>) -> bool {
    badges
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter().any(|b| {
                b.pointer("/musicInlineBadgeRenderer/icon/iconType").and_then(|v| v.as_str())
                    == Some("MUSIC_EXPLICIT_BADGE")
            })
        })
        .unwrap_or(false)
}

fn browse_endpoint(nav: Option<&Value>) -> Option<(String, Option<String>)> {
    let be = nav?.get("browseEndpoint")?;
    let bid = be.get("browseId")?.as_str()?.to_string();
    if bid.is_empty() { return None; }
    let pt = be
        .pointer("/browseEndpointContextSupportedConfigs/browseEndpointContextMusicConfig/pageType")
        .and_then(|v| v.as_str())
        .map(String::from);
    Some((bid, pt))
}

fn watch_video_id(nav: Option<&Value>) -> Option<String> {
    nav?.pointer("/watchEndpoint/videoId")?.as_str().filter(|s| !s.is_empty()).map(String::from)
}

fn continuation_token(conts: Option<&Value>) -> Option<String> {
    for c in conts?.as_array()? {
        if let Some(tok) = c.pointer("/nextContinuationData/continuation").and_then(|v| v.as_str()) {
            return Some(tok.to_string());
        }
    }
    None
}

fn extract_meta_from_runs(runs: &[&Value]) -> (Vec<ArtistRef>, Option<AlbumRef>, Option<u32>) {
    let mut artists = Vec::new();
    let mut seen = HashSet::new();
    let mut album = None;
    let mut dur = None;

    for r in runs {
        let Some(text) = r.get("text").and_then(|v| v.as_str()).map(str::trim) else { continue };
        if text.is_empty() || matches!(text, "•" | "," | "&" | "·") { continue; }
        if let Some(sec) = parse_duration_sec(text) {
            dur = Some(sec);
            continue;
        }
        if let Some((bid, pt)) = browse_endpoint(r.get("navigationEndpoint")) {
            let pt_s = pt.as_deref().unwrap_or("");
            if pt_s == "MUSIC_PAGE_TYPE_ARTIST" || pt_s == "MUSIC_PAGE_TYPE_USER_CHANNEL" || bid.starts_with("UC") {
                if seen.insert(text.to_string()) {
                    artists.push(ArtistRef { name: text.into(), browse_id: Some(bid) });
                }
            } else if pt_s == "MUSIC_PAGE_TYPE_ALBUM" || bid.starts_with("MPREb_") {
                album = Some(AlbumRef { name: text.into(), browse_id: bid });
            }
        }
    }
    (artists, album, dur)
}

fn fallback_artists_from_subtitle(subtitle: &str) -> Vec<ArtistRef> {
    const SKIP: &[&str] = &["song", "video", "album", "single", "ep", "playlist", "artist", "podcast"];
    for part in subtitle.split('•').map(str::trim).filter(|s| !s.is_empty()) {
        let low = part.to_lowercase();
        if SKIP.contains(&low.as_str()) { continue; }
        if parse_duration_sec(part).is_some() { continue; }
        if low.contains("views") || low.contains("plays") || low.contains("subscribers") || low.contains("songs") { continue; }
        if part.len() == 4 && part.parse::<u32>().is_ok() { continue; }
        return vec![ArtistRef { name: part.into(), browse_id: None }];
    }
    vec![]
}

fn extract_year(runs: &[&Value]) -> Option<String> {
    for r in runs {
        if let Some(t) = r.get("text").and_then(|v| v.as_str()).map(str::trim) {
            if t.len() == 4 {
                if let Ok(yr) = t.parse::<u32>() {
                    if (1900..=2100).contains(&yr) { return Some(t.into()); }
                }
            }
        }
    }
    None
}

fn parse_two_row(r: &Value) -> Option<BrowseCardItem> {
    let title = runs_text(r.get("title"))?;
    let thumb = best_thumbnail(r.get("thumbnailRenderer"));
    let explicit = is_explicit(r.get("subtitleBadges"));
    let nav = r.get("navigationEndpoint");
    let sub_runs = runs_list(r.get("subtitle"));
    let sub_txt = runs_text(r.get("subtitle")).unwrap_or_default();

    if let Some(vid) = watch_video_id(nav) {
        let (artists, album, dur) = extract_meta_from_runs(&sub_runs);
        let final_artists = if artists.is_empty() { fallback_artists_from_subtitle(&sub_txt) } else { artists };
        return Some(BrowseCardItem::Song(Track {
            id: vid,
            title,
            artists: final_artists,
            album,
            duration_seconds: dur,
            thumbnail_url: thumb,
            is_explicit: explicit,
            local_file_path: None,
            added_epoch_secs: None,
        }));
    }

    if let Some((bid, pt)) = browse_endpoint(nav) {
        let pt_s = pt.as_deref().unwrap_or("");
        if pt_s == "MUSIC_PAGE_TYPE_ALBUM" || bid.starts_with("MPREb_") {
            let (artists, _, _) = extract_meta_from_runs(&sub_runs);
            let final_artists = if artists.is_empty() { fallback_artists_from_subtitle(&sub_txt) } else { artists };
            return Some(BrowseCardItem::Album(AlbumItem {
                browse_id: bid,
                title,
                artists: final_artists,
                year: extract_year(&sub_runs),
                thumbnail_url: thumb,
                is_explicit: explicit,
            }));
        }
        if pt_s == "MUSIC_PAGE_TYPE_ARTIST" || pt_s == "MUSIC_PAGE_TYPE_USER_CHANNEL" || bid.starts_with("UC") {
            return Some(BrowseCardItem::Artist(ArtistItem {
                browse_id: bid,
                name: title,
                subtitle: if sub_txt.is_empty() { Some("Artist".into()) } else { Some(sub_txt) },
                thumbnail_url: thumb,
            }));
        }
        if pt_s == "MUSIC_PAGE_TYPE_PLAYLIST" || bid.starts_with("VL") || bid.starts_with("RD") {
            let pid = bid.strip_prefix("VL").unwrap_or(&bid).to_string();
            return Some(BrowseCardItem::Playlist(PlaylistItem {
                browse_id: bid,
                playlist_id: pid,
                title,
                author: if sub_txt.is_empty() { Some("YouTube Music".into()) } else { Some(sub_txt) },
                song_count_text: None,
                thumbnail_url: thumb,
            }));
        }
    }
    None
}

fn parse_responsive_item(
    r: &Value,
    default_album: Option<&AlbumRef>,
    default_artists: &[ArtistRef],
    default_thumb: Option<&str>,
) -> Option<BrowseCardItem> {
    let flex_cols: Vec<&Value> = r
        .get("flexColumns")
        .and_then(|v| v.as_array())?
        .iter()
        .filter_map(|c| c.get("musicResponsiveListItemFlexColumnRenderer"))
        .collect();
    let title_obj = flex_cols.first()?.get("text")?;
    let title = runs_text(Some(title_obj))?;
    let thumb = best_thumbnail(r.get("thumbnail")).or_else(|| default_thumb.map(String::from));
    let explicit = is_explicit(r.get("badges"));

    let mut sec_runs = Vec::new();
    let mut sub_parts = Vec::new();
    for col in flex_cols.iter().skip(1) {
        sec_runs.extend(runs_list(col.get("text")));
        if let Some(t) = runs_text(col.get("text")) { sub_parts.push(t); }
    }
    let sub_joined = sub_parts.join(" • ");

    let fixed_dur = r
        .get("fixedColumns")
        .and_then(|v| v.as_array())
        .and_then(|arr| {
            arr.iter().find_map(|fc| {
                runs_text(fc.pointer("/musicResponsiveListItemFixedColumnRenderer/text"))
                    .and_then(|t| parse_duration_sec(&t))
            })
        });

    let mut video_id = r.pointer("/playlistItemData/videoId").and_then(|v| v.as_str()).map(String::from);
    if video_id.is_none() {
        for tr in runs_list(Some(title_obj)) {
            if let Some(vid) = watch_video_id(tr.get("navigationEndpoint")) {
                video_id = Some(vid);
                break;
            }
        }
    }
    if video_id.is_none() {
        video_id = watch_video_id(r.pointer("/overlay/musicItemThumbnailOverlayRenderer/content/musicPlayButtonRenderer/playNavigationEndpoint"));
    }

    if let Some(vid) = video_id {
        let (parsed_artists, parsed_album, run_dur) = extract_meta_from_runs(&sec_runs);
        let artists = if !parsed_artists.is_empty() {
            parsed_artists
        } else if !default_artists.is_empty() {
            default_artists.to_vec()
        } else {
            fallback_artists_from_subtitle(&sub_joined)
        };
        return Some(BrowseCardItem::Song(Track {
            id: vid,
            title,
            artists,
            album: parsed_album.or_else(|| default_album.cloned()),
            duration_seconds: fixed_dur.or(run_dur),
            thumbnail_url: thumb,
            is_explicit: explicit,
            local_file_path: None,
            added_epoch_secs: None,
        }));
    }

    if let Some((bid, pt)) = browse_endpoint(r.get("navigationEndpoint")) {
        let pt_s = pt.as_deref().unwrap_or("");
        if pt_s == "MUSIC_PAGE_TYPE_ALBUM" || bid.starts_with("MPREb_") {
            let (pa, _, _) = extract_meta_from_runs(&sec_runs);
            let artists = if pa.is_empty() { fallback_artists_from_subtitle(&sub_joined) } else { pa };
            return Some(BrowseCardItem::Album(AlbumItem {
                browse_id: bid,
                title,
                artists,
                year: extract_year(&sec_runs),
                thumbnail_url: thumb,
                is_explicit: explicit,
            }));
        }
        if pt_s == "MUSIC_PAGE_TYPE_ARTIST" || pt_s == "MUSIC_PAGE_TYPE_USER_CHANNEL" || bid.starts_with("UC") {
            return Some(BrowseCardItem::Artist(ArtistItem {
                browse_id: bid,
                name: title,
                subtitle: if sub_joined.is_empty() { Some("Artist".into()) } else { Some(sub_joined) },
                thumbnail_url: thumb,
            }));
        }
        if pt_s == "MUSIC_PAGE_TYPE_PLAYLIST" || bid.starts_with("VL") {
            let pid = bid.strip_prefix("VL").unwrap_or(&bid).to_string();
            return Some(BrowseCardItem::Playlist(PlaylistItem {
                browse_id: bid,
                playlist_id: pid,
                title,
                author: if sub_joined.is_empty() { Some("YouTube Music".into()) } else { Some(sub_joined) },
                song_count_text: None,
                thumbnail_url: thumb,
            }));
        }
    }
    None
}

fn parse_mood_btn(nav: &Value) -> Option<MoodCategory> {
    let title = runs_text(nav.get("buttonText"))?;
    let be = nav.pointer("/clickCommand/browseEndpoint")?;
    let browse_id = be.get("browseId")?.as_str()?.to_string();
    let params = be.get("params").and_then(|v| v.as_str()).map(String::from);
    let col = nav.pointer("/solid/leftStripeColor").and_then(|v| v.as_u64()).unwrap_or(0xFFFA2D48) as u32;
    let rgb = [((col >> 16) & 0xFF) as u8, ((col >> 8) & 0xFF) as u8, (col & 0xFF) as u8];
    Some(MoodCategory { title, browse_id, params, stripe_rgb: rgb })
}

fn parse_section(entry: &Value) -> (Option<HomeSection>, Vec<MoodCategory>) {
    if let Some(carousel) = entry.get("musicCarouselShelfRenderer") {
        let hdr = carousel.pointer("/header/musicCarouselShelfBasicHeaderRenderer");
        let title = hdr.and_then(|h| runs_text(h.get("title"))).unwrap_or_else(|| "Recommended".into());
        let strapline = hdr.and_then(|h| runs_text(h.get("strapline")));
        let mut moods = Vec::new();
        let mut items = Vec::new();
        let mut resp_count = 0usize;

        if let Some(arr) = carousel.get("contents").and_then(|v| v.as_array()) {
            for e in arr {
                if let Some(nb) = e.get("musicNavigationButtonRenderer") {
                    if let Some(m) = parse_mood_btn(nb) { moods.push(m); }
                } else if let Some(tr) = e.get("musicTwoRowItemRenderer") {
                    if let Some(it) = parse_two_row(tr) { items.push(it); }
                } else if let Some(rp) = e.get("musicResponsiveListItemRenderer") {
                    if let Some(it) = parse_responsive_item(rp, None, &[], None) {
                        resp_count += 1;
                        items.push(it);
                    }
                }
            }
        }
        if !moods.is_empty() { return (None, moods); }
        if items.is_empty() { return (None, vec![]); }
        let is_quick = resp_count > 0 && resp_count >= items.len() / 2;
        return (Some(HomeSection { title, strapline, items, is_quick_picks: is_quick }), vec![]);
    }

    if let Some(shelf) = entry.get("musicShelfRenderer") {
        let title = runs_text(shelf.get("title")).unwrap_or_else(|| "Songs".into());
        let items: Vec<_> = shelf
            .get("contents")
            .and_then(|v| v.as_array())
            .map(|arr| {
                arr.iter()
                    .filter_map(|e| e.get("musicResponsiveListItemRenderer"))
                    .filter_map(|r| parse_responsive_item(r, None, &[], None))
                    .collect()
            })
            .unwrap_or_default();
        if items.is_empty() { return (None, vec![]); }
        return (Some(HomeSection { title, strapline: None, items, is_quick_picks: true }), vec![]);
    }

    if let Some(grid) = entry.get("gridRenderer") {
        let title = runs_text(grid.pointer("/header/gridHeaderRenderer/title")).unwrap_or_else(|| "Browse".into());
        let mut moods = Vec::new();
        let mut items = Vec::new();
        if let Some(arr) = grid.get("items").and_then(|v| v.as_array()) {
            for e in arr {
                if let Some(nb) = e.get("musicNavigationButtonRenderer") {
                    if let Some(m) = parse_mood_btn(nb) { moods.push(m); }
                } else if let Some(tr) = e.get("musicTwoRowItemRenderer") {
                    if let Some(it) = parse_two_row(tr) { items.push(it); }
                }
            }
        }
        if !moods.is_empty() { return (None, moods); }
        if items.is_empty() { return (None, vec![]); }
        return (Some(HomeSection { title, strapline: None, items, is_quick_picks: false }), vec![]);
    }

    (None, vec![])
}

fn parse_card_shelf(card: &Value) -> (Option<BrowseCardItem>, Vec<BrowseCardItem>) {
    let title = runs_text(card.get("title")).unwrap_or_default();
    let sub = runs_text(card.get("subtitle")).unwrap_or_default();
    let sub_runs = runs_list(card.get("subtitle"));
    let thumb = best_thumbnail(card.get("thumbnail"));
    let on_tap = card.get("onTap");
    let mut top = None;

    if !title.is_empty() {
        if let Some(vid) = watch_video_id(on_tap) {
            let (artists, album, dur) = extract_meta_from_runs(&sub_runs);
            let final_artists = if artists.is_empty() { fallback_artists_from_subtitle(&sub) } else { artists };
            top = Some(BrowseCardItem::Song(Track {
                id: vid,
                title,
                artists: final_artists,
                album,
                duration_seconds: dur,
                thumbnail_url: thumb,
                is_explicit: false,
                local_file_path: None,
                added_epoch_secs: None,
            }));
        } else if let Some((bid, pt)) = browse_endpoint(on_tap) {
            let pt_s = pt.as_deref().unwrap_or("");
            if pt_s == "MUSIC_PAGE_TYPE_ARTIST" || bid.starts_with("UC") {
                top = Some(BrowseCardItem::Artist(ArtistItem { browse_id: bid, name: title, subtitle: Some(sub), thumbnail_url: thumb }));
            } else if pt_s == "MUSIC_PAGE_TYPE_ALBUM" || bid.starts_with("MPREb_") {
                let (pa, _, _) = extract_meta_from_runs(&sub_runs);
                top = Some(BrowseCardItem::Album(AlbumItem {
                    browse_id: bid,
                    title,
                    artists: if pa.is_empty() { fallback_artists_from_subtitle(&sub) } else { pa },
                    year: extract_year(&sub_runs),
                    thumbnail_url: thumb,
                    is_explicit: false,
                }));
            } else {
                let pid = bid.strip_prefix("VL").unwrap_or(&bid).to_string();
                top = Some(BrowseCardItem::Playlist(PlaylistItem {
                    browse_id: bid,
                    playlist_id: pid,
                    title,
                    author: Some(sub),
                    song_count_text: None,
                    thumbnail_url: thumb,
                }));
            }
        }
    }

    let subs: Vec<_> = card
        .get("contents")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|e| e.get("musicResponsiveListItemRenderer"))
                .filter_map(|r| parse_responsive_item(r, None, &[], None))
                .collect()
        })
        .unwrap_or_default();

    (top, subs)
}

fn parse_panel_video(vr: &Value) -> Option<Track> {
    let vid = vr.get("videoId")?.as_str()?.to_string();
    let title = runs_text(vr.get("title"))?;
    let mut runs = runs_list(vr.get("longBylineText"));
    runs.extend(runs_list(vr.get("shortBylineText")));
    let (artists, album, _) = extract_meta_from_runs(&runs);
    let fb = runs_text(vr.get("shortBylineText")).unwrap_or_default();
    let final_artists = if artists.is_empty() { fallback_artists_from_subtitle(&fb) } else { artists };
    let dur = runs_text(vr.get("lengthText")).and_then(|s| parse_duration_sec(&s));
    let thumb = best_thumbnail(vr.get("thumbnail"));
    Some(Track {
        id: vid,
        title,
        artists: final_artists,
        album,
        duration_seconds: dur,
        thumbnail_url: thumb,
        is_explicit: is_explicit(vr.get("badges")),
        local_file_path: None,
        added_epoch_secs: None,
    })
}
