# Convx Desktop

**A community desktop port of [Convx](https://github.com/cosmictaserdev-creator/Convx) for macOS, Linux, and Windows.**

Ad-free YouTube Music streaming, non-premium (Free & Premium) Spotify playlist import, Apple Music–style word-synced lyrics, 10-band equalizer, crossfade, offline downloads, and local library management—bringing Convx's calm, Liquid Glass experience to desktop.

> **Upstream Project:** Built as a community port of [cosmictaserdev-creator/Convx](https://github.com/cosmictaserdev-creator/Convx) by Aryan (Cosmic Taser). All original design language, client architecture, and licensing remain GPL-3.0.

---

## Platform Architecture

| Platform | Target Architectures | Stack | Highlights |
| :--- | :--- | :--- | :--- |
| **macOS 26+** | **Apple Silicon (`arm64`)** + **Intel (`x86_64`)** Universal `.app` | Native **SwiftUI + AVFoundation + WebKit** ([`macos/`](macos/)) | Authentic macOS 26 `.glassEffect()` Liquid Glass, `Music.app`-inspired sidebar & floating player pill, built-in WebView YouTube Music & Spotify sign-in, isolated `PlaybackClock` (0% idle CPU), hardware-downsampled artwork cache, Apple Motion Canvas |
| **Linux** | **`x86_64`** & **`aarch64` (ARM64)** | Native **Rust (`eframe`/`wgpu` + `symphonia` + `miniaudio`)** ([`desktop-rust/`](desktop-rust/)) | Single stripped binary (glibc 2.31+), Wayland & X11, PulseAudio/PipeWire/ALSA loaded dynamically via `dlopen` (zero audio link-time deps), pure-Rust TLS (`rustls`) & AAC/MP3/FLAC/OGG decoding |
| **Windows** | **`x86_64`** & **`aarch64` (ARM64)** | Native **Rust (`eframe`/`wgpu` + `symphonia` + `miniaudio`)** ([`desktop-rust/`](desktop-rust/)) | Single GUI `.exe`, DirectX 12 / Vulkan GPU rendering, native WASAPI audio output, zero external runtime DLLs |

---

## Key Features

- **Ad-Free YouTube Music Streaming:** Multi-client InnerTube resolver (`VISIONOS`, `ANDROID_VR`, `IOS`, `TVHTML5`) with automatic `visitorData` refresh, past-1.5 MB stream verification, and bounded byte-range chunked streaming/seeking (zero HTTP 403 mid-track cutoffs).
- **Non-Premium Spotify Account Connection:** Connect Free or Premium Spotify accounts via Spotify's Pathfinder GraphQL API (with automatic persisted query hash refresh + REST fallback) and stream imported playlists ad-free.
- **Word-Synced Lyrics:** Multi-provider pipeline (Apple Music TTML word-level sync with duet alignment & background vocals → LyricsPlus → LRCLIB → YouTube Music fallback).
- **Audio & Playback Controls:** Real-time 10-band peaking EQ + presets, smooth crossfade (0–12 s), playback speed (0.5×–2.0×), interactive Convx waveform seek bar, sleep timer, shuffle/repeat, and Watch Next radio autoplay.
- **Offline & Local Music:** Bounded-range offline `.m4a` downloads plus local folder scanning (MP3, M4A, FLAC, WAV, OGG).
- **Performance First:**
  - macOS isolates 10 Hz scrubber/lyrics ticks into `PlaybackClock` so the sidebar, Home grid, track rows, and Liquid Glass surfaces never redraw during playback; `ImageIO` downsamples thumbnails off the main thread.
  - Linux & Windows run natively compiled Rust with lock-free audio ring buffers and zero Electron/Chromium memory overhead.

---

## Downloads

Pre-built binaries for all 6 architectures are attached to **GitHub Releases** (with `SHA256SUMS.txt`):
- `Convx-2.0.4-macos-universal.zip` (Apple Silicon + Intel)
- `Convx-2.0.4-macos-arm64.zip` (Apple Silicon)
- `Convx-2.0.4-macos-x64.zip` (Intel)
- `convx-2.0.4-linux-x64.tar.gz`
- `convx-2.0.4-linux-arm64.tar.gz`
- `convx-2.0.4-windows-x64.zip`
- `convx-2.0.4-windows-arm64.zip`

---

## Build from Source

### macOS (Apple Silicon & Intel)
Requires macOS 26 SDK / Swift 6.2+:
```bash
./scripts/build_macos.sh
```
Run the built-in end-to-end verification (InnerTube feeds, live `AVPlayer` + 10-band EQ playback + 115 s mid-track seek, TTML lyrics, Watch Next radio):
```bash
dist/Convx-macos-universal.app/Contents/MacOS/Convx --self-test
```

### Linux (x64 & ARM64) and Windows (x64 & ARM64)
Requires Rust + [`cargo-zigbuild`](https://github.com/rust-cross/cargo-zigbuild) + Zig:
```bash
./scripts/build_all.sh
```
Run the pure-Rust end-to-end self-test (including Symphonia AAC decoding + mid-track seek):
```bash
cd desktop-rust && cargo run --release -- --self-test
```

---

## License & Credits

Licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

Full credit to [Aryan (Cosmic Taser)](https://github.com/cosmictaserdev-creator) and all [Convx](https://github.com/cosmictaserdev-creator/Convx) contributors.
