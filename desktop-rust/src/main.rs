#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod api;
mod audio;
mod models;
mod store;
mod ui;

use crate::api::innertube::InnerTubeClient;
use crate::api::lyrics::LyricsClient;
use crate::audio::engine::AudioEngine;
use crate::models::{AlbumRef, ArtistRef, AudioQuality, SearchScope, Track};
use crate::store::AppStorage;
use crate::ui::app::ConvxApp;
use std::sync::Arc;

const APP_ICON_PNG: &[u8] = include_bytes!("../assets/AppIcon.png");

fn main() -> eframe::Result<()> {
    let rt = Arc::new(
        tokio::runtime::Builder::new_multi_thread()
            .enable_all()
            .worker_threads(4)
            .build()
            .expect("tokio runtime"),
    );

    if std::env::args().any(|a| a == "--self-test") {
        rt.block_on(run_self_test(rt.clone()));
        return Ok(());
    }

    let mut viewport = egui::ViewportBuilder::default()
        .with_title("Convx")
        .with_inner_size([1260.0, 820.0])
        .with_min_inner_size([920.0, 600.0])
        .with_transparent(false);

    if let Ok(img) = image::load_from_memory(APP_ICON_PNG) {
        let rgba = img.to_rgba8();
        let (w, h) = rgba.dimensions();
        viewport = viewport.with_icon(egui::IconData {
            rgba: rgba.into_raw(),
            width: w,
            height: h,
        });
    }

    let native_options = eframe::NativeOptions {
        viewport,
        ..Default::default()
    };

    eframe::run_native(
        "Convx",
        native_options,
        Box::new(move |cc| Ok(Box::new(ConvxApp::new(cc, rt)))),
    )
}

async fn run_self_test(rt: Arc<tokio::runtime::Runtime>) {
    println!("=== Convx Rust Cross-Platform End-to-End Self-Test ===");
    let yt = InnerTubeClient::new();
    let lyrics = LyricsClient::new();
    let storage = AppStorage::new();
    let engine = AudioEngine::new(rt.handle().clone(), yt.clone(), storage.downloads_dir.clone());

    let home = yt.fetch_home(None, None).await.expect("home");
    println!("[PASS] Home Feed: {} chips, {} sections", home.chips.len(), home.sections.len());

    let explore = yt.fetch_explore().await.expect("explore");
    println!("[PASS] Explore Feed: {} sections, {} moods", explore.sections.len(), explore.moods.len());

    let charts = yt.fetch_charts().await.expect("charts");
    println!("[PASS] Charts: {} sections", charts.len());

    let search = yt.search("The Weeknd Blinding Lights", SearchScope::All).await.expect("search");
    let count: usize = search.sections.iter().map(|s| s.items.len()).sum();
    println!("[PASS] Search: top={:?}, sections={}, items={}", search.top_result.as_ref().map(|t| t.title()), search.sections.len(), count);

    let album = yt.fetch_album("MPREb_TH6Wut5eTMQ").await.expect("album");
    println!("[PASS] Album Detail: {} — {} tracks", album.album.title, album.tracks.len());

    let artist = yt.fetch_artist("UClYV6hHlupm_S_ObS1W-DYw").await.expect("artist");
    println!("[PASS] Artist Detail: {} — {} top songs, {} shelves", artist.artist.name, artist.top_songs.len(), artist.sections.len());

    let stream = yt.resolve_audio_stream("fHI8X4OXluQ", AudioQuality::High).await.expect("stream");
    println!("[PASS] Ad-Free Stream Resolved: {} ({} bytes, {} bps)", stream.quality_label, stream.content_length, stream.bitrate);

    let eng_clone = engine.clone();
    let frames = tokio::task::spawn_blocking(move || eng_clone.verify_stream_decode(stream))
        .await
        .expect("join")
        .expect("symphonia decode");
    println!("[PASS] Pure-Rust Symphonia + RangedHttpSource AAC Decode Verified: {frames} PCM frames decoded!");

    let test_track = Track {
        id: "fHI8X4OXluQ".into(),
        title: "Blinding Lights".into(),
        artists: vec![ArtistRef { name: "The Weeknd".into(), browse_id: None }],
        album: Some(AlbumRef { name: "After Hours".into(), browse_id: "MPREb_TH6Wut5eTMQ".into() }),
        duration_seconds: Some(200),
        thumbnail_url: None,
        is_explicit: false,
        local_file_path: None,
        added_epoch_secs: None,
    };
    let lyr = lyrics.fetch_lyrics(&test_track, &yt).await.expect("lyrics");
    println!("[PASS] Lyrics: provider={}, lines={}, word_synced={}", lyr.provider, lyr.lines.len(), lyr.is_word_synced);

    let (next_tracks, lyr_id) = yt.fetch_watch_next("fHI8X4OXluQ").await.expect("next");
    println!("[PASS] Watch Next Radio: {} queued tracks, lyrics_id={:?}", next_tracks.len(), lyr_id);
    println!("=== ALL RUST SELF-TESTS PASSED ===");
}
