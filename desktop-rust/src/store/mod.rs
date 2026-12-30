use crate::api::innertube::InnerTubeClient;
use crate::models::*;
use egui::{Color32, ColorImage, Context, TextureHandle, TextureOptions};
use parking_lot::Mutex;
use reqwest::Client;
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::PathBuf;
use std::sync::Arc;
use tokio::runtime::Handle;
use walkdir::WalkDir;

// MARK: - Persistent Library, Downloads & Async GPU Artwork Texture + Palette Cache

#[derive(Clone, Copy, Debug)]
pub struct ArtworkPalette {
    pub c0: Color32,
    pub c1: Color32,
    pub c2: Color32,
    pub c3: Color32,
    pub accent: Color32,
}

impl Default for ArtworkPalette {
    fn default() -> Self {
        Self {
            c0: Color32::from_rgb(44, 24, 52),
            c1: Color32::from_rgb(76, 22, 42),
            c2: Color32::from_rgb(24, 34, 62),
            c3: Color32::from_rgb(20, 20, 28),
            accent: Color32::from_rgb(250, 45, 72),
        }
    }
}

pub struct AppStorage {
    #[allow(dead_code)]
    pub data_dir: PathBuf,
    pub downloads_dir: PathBuf,
    pub cache_dir: PathBuf,
    pub store_path: PathBuf,
}

impl AppStorage {
    pub fn new() -> Self {
        let base = dirs::data_local_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join("Convx");
        let downloads_dir = base.join("Downloads");
        let cache_dir = dirs::cache_dir()
            .unwrap_or_else(|| base.clone())
            .join("Convx")
            .join("Artwork");
        let _ = fs::create_dir_all(&base);
        let _ = fs::create_dir_all(&downloads_dir);
        let _ = fs::create_dir_all(&cache_dir);
        let store_path = base.join("library_rust_v1.json");
        Self { data_dir: base, downloads_dir, cache_dir, store_path }
    }

    pub fn load(&self) -> LibrarySnapshot {
        fs::read_to_string(&self.store_path)
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    pub fn save(&self, snap: &LibrarySnapshot) {
        if let Ok(json) = serde_json::to_string(snap) {
            let tmp = self.store_path.with_extension("json.tmp");
            if fs::write(&tmp, json).is_ok() {
                let _ = fs::rename(tmp, &self.store_path);
            }
        }
    }

    pub fn downloaded_ids(&self) -> HashSet<String> {
        fs::read_dir(&self.downloads_dir)
            .ok()
            .map(|rd| {
                rd.flatten()
                    .filter_map(|e| {
                        let p = e.path();
                        if p.extension().and_then(|x| x.to_str()) == Some("m4a") {
                            p.file_stem().and_then(|s| s.to_str()).map(String::from)
                        } else {
                            None
                        }
                    })
                    .collect()
            })
            .unwrap_or_default()
    }

    pub fn total_downloads_bytes(&self) -> u64 {
        fs::read_dir(&self.downloads_dir)
            .ok()
            .map(|rd| rd.flatten().filter_map(|e| e.metadata().ok()).map(|m| m.len()).sum())
            .unwrap_or(0)
    }
}

/// Chunked bounded-range offline .m4a downloader
pub async fn download_track_offline(
    yt: InnerTubeClient,
    track: Track,
    quality: AudioQuality,
    downloads_dir: PathBuf,
    progress_map: Arc<Mutex<HashMap<String, f32>>>,
) -> Result<PathBuf, String> {
    progress_map.lock().insert(track.id.clone(), 0.02);
    let res = async {
        let stream = yt.resolve_audio_stream(&track.id, quality).await?;
        let dest = downloads_dir.join(format!("{}.m4a", track.id));
        let tmp = downloads_dir.join(format!("{}.m4a.part", track.id));
        let mut out = Vec::with_capacity(stream.content_length as usize);

        let chunk = 524_288u64;
        let mut pos = 0u64;
        let total = stream.content_length;
        let http = yt.http_client();

        while pos < total {
            let end = (pos + chunk - 1).min(total - 1);
            let resp = http
                .get(&stream.url)
                .header("User-Agent", &stream.user_agent)
                .header("Accept-Encoding", "identity")
                .header("Range", format!("bytes={pos}-{end}"))
                .send()
                .await
                .map_err(|e| e.to_string())?;
            if !(200..300).contains(&resp.status().as_u16()) {
                return Err(format!("Download HTTP {}", resp.status().as_u16()));
            }
            let bytes = resp.bytes().await.map_err(|e| e.to_string())?;
            if bytes.is_empty() { break; }
            out.extend_from_slice(&bytes);
            pos += bytes.len() as u64;
            progress_map.lock().insert(track.id.clone(), (pos as f32 / total.max(1) as f32).min(0.99));
        }

        fs::write(&tmp, &out).map_err(|e| e.to_string())?;
        fs::rename(&tmp, &dest).map_err(|e| e.to_string())?;
        Ok(dest)
    }
    .await;

    progress_map.lock().remove(&track.id);
    res
}

/// Scans local macOS/Linux/Windows folders for MP3, M4A, FLAC, WAV, OGG
pub fn scan_local_folders(folders: &[String]) -> Vec<Track> {
    const EXTS: &[&str] = &["mp3", "m4a", "flac", "wav", "ogg", "aac", "alac"];
    let mut tracks = Vec::new();
    for folder in folders {
        for entry in WalkDir::new(folder).follow_links(true).into_iter().flatten() {
            let path = entry.path();
            if !path.is_file() { continue; }
            let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase();
            if !EXTS.contains(&ext.as_str()) { continue; }
            let title = path.file_stem().and_then(|s| s.to_str()).unwrap_or("Unknown").to_string();
            let artist = path
                .parent()
                .and_then(|p| p.file_name())
                .and_then(|s| s.to_str())
                .unwrap_or("Local Music")
                .to_string();
            let mut hasher = Sha256::new();
            hasher.update(path.to_string_lossy().as_bytes());
            let hash_hex: String = hasher.finalize().iter().take(8).map(|b| format!("{b:02x}")).collect();
            tracks.push(Track {
                id: format!("local:{hash_hex}"),
                title,
                artists: vec![ArtistRef { name: artist, browse_id: None }],
                album: None,
                duration_seconds: None,
                thumbnail_url: None,
                is_explicit: false,
                local_file_path: Some(path.to_string_lossy().to_string()),
                added_epoch_secs: Some(chrono::Utc::now().timestamp()),
            });
        }
    }
    tracks.sort_by(|a, b| a.title.to_lowercase().cmp(&b.title.to_lowercase()));
    tracks
}

// MARK: - Zero-Lag Async GPU Artwork Texture Cache + 4-Color Palette Extractor

pub struct ArtworkManager {
    http: Client,
    rt: Handle,
    cache_dir: PathBuf,
    textures: HashMap<String, TextureHandle>,
    palettes: HashMap<String, ArtworkPalette>,
    in_flight: HashSet<String>,
    pending: Arc<Mutex<Vec<(String, ColorImage, ArtworkPalette)>>>,
}

impl ArtworkManager {
    pub fn new(rt: Handle, cache_dir: PathBuf) -> Self {
        Self {
            http: Client::builder().timeout(std::time::Duration::from_secs(12)).build().expect("art http"),
            rt,
            cache_dir,
            textures: HashMap::new(),
            palettes: HashMap::new(),
            in_flight: HashSet::new(),
            pending: Arc::new(Mutex::new(Vec::new())),
        }
    }

    /// Uploads at most 6 decoded images per frame onto the GPU so scrolling stays locked at 120 FPS!
    pub fn poll_uploads(&mut self, ctx: &Context) {
        let mut batch = Vec::new();
        {
            let mut guard = self.pending.lock();
            let take = guard.len().min(6);
            batch.extend(guard.drain(..take));
        }
        for (url, img, palette) in batch {
            let handle = ctx.load_texture(&url, img, TextureOptions::LINEAR);
            self.textures.insert(url.clone(), handle);
            self.palettes.insert(url.clone(), palette);
            self.in_flight.remove(&url);
        }
        // Keep texture cache bounded for low VRAM (~260 covers)
        if self.textures.len() > 260 {
            let drop_keys: Vec<String> = self.textures.keys().take(60).cloned().collect();
            for k in drop_keys {
                self.textures.remove(&k);
            }
        }
    }

    pub fn get_or_request(&mut self, url: &str, ctx: &Context) -> Option<&TextureHandle> {
        if self.textures.contains_key(url) {
            return self.textures.get(url);
        }
        if !self.in_flight.contains(url) {
            self.in_flight.insert(url.to_string());
            let u = url.to_string();
            let http = self.http.clone();
            let cache_dir = self.cache_dir.clone();
            let pending = self.pending.clone();
            let repaint_ctx = ctx.clone();

            self.rt.spawn(async move {
                let mut h = Sha256::new();
                h.update(u.as_bytes());
                let key: String = h.finalize().iter().take(16).map(|b| format!("{b:02x}")).collect();
                let disk_path = cache_dir.join(&key);

                let raw = if let Ok(b) = fs::read(&disk_path) {
                    Some(b)
                } else if let Ok(resp) = http.get(&u).send().await {
                    if resp.status().is_success() {
                        if let Ok(b) = resp.bytes().await {
                            let v = b.to_vec();
                            let _ = fs::write(&disk_path, &v);
                            Some(v)
                        } else {
                            None
                        }
                    } else {
                        None
                    }
                } else {
                    None
                };

                if let Some(bytes) = raw {
                    let decoded = tokio::task::spawn_blocking(move || {
                        let img = image::load_from_memory(&bytes).ok()?;
                        let resized = img.thumbnail(320, 320).to_rgba8();
                        let (w, h) = resized.dimensions();
                        let palette = extract_palette(&resized);
                        let color_img = ColorImage::from_rgba_unmultiplied([w as usize, h as usize], &resized);
                        Some((color_img, palette))
                    })
                    .await
                    .ok()
                    .flatten();

                    if let Some((color_img, palette)) = decoded {
                        pending.lock().push((u, color_img, palette));
                        repaint_ctx.request_repaint();
                    }
                }
            });
        }
        None
    }

    pub fn palette_for(&self, url: &str) -> ArtworkPalette {
        self.palettes.get(url).copied().unwrap_or_default()
    }

    pub fn clear_cache(&mut self) {
        self.textures.clear();
        self.palettes.clear();
        self.in_flight.clear();
        if let Ok(rd) = fs::read_dir(&self.cache_dir) {
            for e in rd.flatten() { let _ = fs::remove_file(e.path()); }
        }
    }
}

fn extract_palette(img: &image::RgbaImage) -> ArtworkPalette {
    let (w, h) = img.dimensions();
    if w == 0 || h == 0 { return ArtworkPalette::default(); }
    let mut sums = [[0.0f64; 4]; 4];
    let mut best_sat = -1.0f64;
    let mut best_rgb = [250u8, 45, 72];
    let step_x = (w / 24).max(1);
    let step_y = (h / 24).max(1);

    let mut y = 0;
    while y < h {
        let mut x = 0;
        while x < w {
            let p = img.get_pixel(x, y).0;
            let q = (if y >= h / 2 { 2 } else { 0 }) + (if x >= w / 2 { 1 } else { 0 });
            sums[q][0] += p[0] as f64;
            sums[q][1] += p[1] as f64;
            sums[q][2] += p[2] as f64;
            sums[q][3] += 1.0;

            let r = p[0] as f64 / 255.0;
            let g = p[1] as f64 / 255.0;
            let b = p[2] as f64 / 255.0;
            let mx = r.max(g).max(b);
            let mn = r.min(g).min(b);
            let sat = if mx > 0.0 { (mx - mn) / mx } else { 0.0 };
            let lum = 0.299 * r + 0.587 * g + 0.114 * b;
            if lum > 0.22 && lum < 0.85 {
                let score = sat * 2.0 - (lum - 0.52).abs();
                if score > best_sat {
                    best_sat = score;
                    best_rgb = [p[0], p[1], p[2]];
                }
            }
            x += step_x;
        }
        y += step_y;
    }

    let tune = |s: [f64; 4]| -> Color32 {
        if s[3] <= 0.0 { return Color32::from_rgb(24, 24, 34); }
        let r = ((s[0] / s[3]) * 0.72).clamp(18.0, 175.0) as u8;
        let g = ((s[1] / s[3]) * 0.72).clamp(18.0, 175.0) as u8;
        let b = ((s[2] / s[3]) * 0.72).clamp(18.0, 175.0) as u8;
        Color32::from_rgb(r, g, b)
    };

    ArtworkPalette {
        c0: tune(sums[0]),
        c1: tune(sums[1]),
        c2: tune(sums[2]),
        c3: tune(sums[3]),
        accent: if best_sat > 0.22 {
            Color32::from_rgb(best_rgb[0].max(90), best_rgb[1].max(40), best_rgb[2].max(55))
        } else {
            Color32::from_rgb(250, 45, 72)
        },
    }
}
