use crate::api::innertube::{InnerTubeClient, ResolvedStream};
use crate::audio::dsp::{EqProcessor, SharedEqParams};
use crate::audio::ranged_source::RangedHttpSource;
use crate::models::{AudioQuality, RepeatMode, Track};
use parking_lot::Mutex;
use ringbuf::traits::{Consumer, Observer, Producer, Split};
use ringbuf::HeapRb;
use std::ffi::c_void;
use std::fs::File;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use symphonia::core::audio::SampleBuffer;
use symphonia::core::codecs::{DecoderOptions, CODEC_TYPE_NULL};
use symphonia::core::errors::Error as SymphoniaError;
use symphonia::core::formats::{FormatOptions, SeekMode, SeekTo};
use symphonia::core::io::{MediaSource, MediaSourceStream};
use symphonia::core::meta::MetadataOptions;
use symphonia::core::probe::Hint;
use symphonia::core::units::Time;
use tokio::runtime::Handle;

// MARK: - C FFI Bridge to miniaudio (CoreAudio on macOS, PulseAudio/ALSA dlopen on Linux, WASAPI on Windows)

type AudioCallbackFn = extern "C" fn(*mut f32, u32, u32, *mut c_void);

extern "C" {
    fn convx_audio_init(sample_rate: u32, channels: u32, cb: AudioCallbackFn, userdata: *mut c_void) -> *mut c_void;
    fn convx_audio_start(handle: *mut c_void) -> i32;
    fn convx_audio_stop(handle: *mut c_void) -> i32;
    fn convx_audio_destroy(handle: *mut c_void);
}

const OUTPUT_SAMPLE_RATE: u32 = 48_000;
const OUTPUT_CHANNELS: u32 = 2;
const RING_CAPACITY: usize = 48_000 * 2 * 3; // 3 seconds stereo float buffer

struct OutputCallbackCtx {
    consumer: ringbuf::HeapCons<f32>,
    is_playing: Arc<AtomicBool>,
    volume_bits: Arc<AtomicU32>,
    is_muted: Arc<AtomicBool>,
    eq_params: SharedEqParams,
    eq_proc: EqProcessor,
    #[allow(dead_code)]
    played_frames: Arc<AtomicU64>,
    fade_gain: f32,
    flush_ring: Arc<AtomicBool>,
    crossfade_secs_bits: Arc<AtomicU32>,
    duration_ms: Arc<AtomicU64>,
    position_ms: Arc<AtomicU64>,
}

extern "C" fn audio_output_callback(output: *mut f32, frame_count: u32, channels: u32, userdata: *mut c_void) {
    let total_samples = (frame_count as usize) * (channels as usize);
    let slice = unsafe { std::slice::from_raw_parts_mut(output, total_samples) };
    if userdata.is_null() {
        slice.fill(0.0);
        return;
    }
    let ctx = unsafe { &mut *(userdata as *mut OutputCallbackCtx) };
    if ctx.flush_ring.swap(false, Ordering::AcqRel) {
        ctx.consumer.clear();
        ctx.fade_gain = 0.0;
    }
    if !ctx.is_playing.load(Ordering::Relaxed) {
        slice.fill(0.0);
        return;
    }

    let read = ctx.consumer.pop_slice(slice);
    if read < slice.len() {
        slice[read..].fill(0.0);
    }

    // Apply real-time 10-band biquad EQ
    ctx.eq_proc.sync(&ctx.eq_params);
    ctx.eq_proc.process_stereo_interleaved(slice);

    // Apply volume, mute, and gentle click-free ramp / crossfade envelope
    let muted = ctx.is_muted.load(Ordering::Relaxed);
    let target_vol = if muted { 0.0 } else { f32::from_bits(ctx.volume_bits.load(Ordering::Relaxed)).clamp(0.0, 1.0) };

    let cf_secs = f32::from_bits(ctx.crossfade_secs_bits.load(Ordering::Relaxed));
    let dur_ms = ctx.duration_ms.load(Ordering::Relaxed) as f64;
    let pos_ms = ctx.position_ms.load(Ordering::Relaxed) as f64;
    let mut env = 1.0f32;
    if cf_secs > 0.5 && dur_ms > (cf_secs as f64 * 1000.0 + 4000.0) {
        let cf_ms = cf_secs as f64 * 1000.0;
        if pos_ms < cf_ms {
            env = ((pos_ms / cf_ms) as f32).clamp(0.05, 1.0);
        } else if dur_ms - pos_ms < cf_ms {
            env = (((dur_ms - pos_ms) / cf_ms) as f32).clamp(0.05, 1.0);
        }
    }

    let final_target = target_vol * env;
    for frame in slice.chunks_exact_mut(2) {
        ctx.fade_gain += (final_target - ctx.fade_gain) * 0.004;
        frame[0] *= ctx.fade_gain;
        frame[1] *= ctx.fade_gain;
    }

    if read > 0 {
        let frames_read = (read / channels as usize) as u64;
        ctx.played_frames.fetch_add(frames_read, Ordering::Relaxed);
    }
}

// MARK: - Playback State Snapshot (Lock-free / Cheap Polling at 120 FPS)

#[derive(Debug, Clone)]
pub struct PlayerSnapshot {
    pub current_track: Option<Track>,
    pub queue: Vec<Track>,
    pub current_index: isize,
    pub is_playing: bool,
    pub is_loading: bool,
    pub current_time_sec: f64,
    pub duration_sec: f64,
    pub volume: f32,
    pub is_muted: bool,
    pub is_shuffled: bool,
    pub repeat_mode: RepeatMode,
    #[allow(dead_code)]
    pub playback_speed: f32,
    pub quality_badge: String,
    pub error_message: Option<String>,
    pub waveform_bars: Vec<f32>,
    pub sleep_timer_end: Option<Instant>,
    pub sleep_end_of_track: bool,
    pub track_ended_flag: bool,
}

struct SharedEngineState {
    current_track: Option<Track>,
    queue: Vec<Track>,
    original_queue: Vec<Track>,
    current_index: isize,
    is_loading: bool,
    is_shuffled: bool,
    repeat_mode: RepeatMode,
    quality_badge: String,
    error_message: Option<String>,
    waveform_bars: Vec<f32>,
    sleep_timer_end: Option<Instant>,
    sleep_end_of_track: bool,
    track_ended_flag: bool,
    pending_seek_sec: Option<f64>,
    active_cancel: Option<Arc<AtomicBool>>,
}

pub struct AudioEngine {
    rt: Handle,
    yt: InnerTubeClient,
    state: Arc<Mutex<SharedEngineState>>,
    producer: Arc<Mutex<ringbuf::HeapProd<f32>>>,
    is_playing: Arc<AtomicBool>,
    volume_bits: Arc<AtomicU32>,
    is_muted: Arc<AtomicBool>,
    speed_bits: Arc<AtomicU32>,
    crossfade_secs_bits: Arc<AtomicU32>,
    position_ms: Arc<AtomicU64>,
    duration_ms: Arc<AtomicU64>,
    #[allow(dead_code)]
    played_frames: Arc<AtomicU64>,
    flush_ring: Arc<AtomicBool>,
    pub eq_params: SharedEqParams,
    device_handle: Mutex<usize>,
    cb_ctx_ptr: Mutex<usize>,
    downloads_dir: std::path::PathBuf,
}

impl AudioEngine {
    pub fn new(rt: Handle, yt: InnerTubeClient, downloads_dir: std::path::PathBuf) -> Arc<Self> {
        let rb = HeapRb::<f32>::new(RING_CAPACITY);
        let (prod, cons) = rb.split();

        let is_playing = Arc::new(AtomicBool::new(false));
        let volume_bits = Arc::new(AtomicU32::new(0.85_f32.to_bits()));
        let is_muted = Arc::new(AtomicBool::new(false));
        let speed_bits = Arc::new(AtomicU32::new(1.0_f32.to_bits()));
        let crossfade_secs_bits = Arc::new(AtomicU32::new(0.0_f32.to_bits()));
        let position_ms = Arc::new(AtomicU64::new(0));
        let duration_ms = Arc::new(AtomicU64::new(0));
        let played_frames = Arc::new(AtomicU64::new(0));
        let flush_ring = Arc::new(AtomicBool::new(false));
        let eq_params = SharedEqParams::new();

        let ctx = Box::new(OutputCallbackCtx {
            consumer: cons,
            is_playing: is_playing.clone(),
            volume_bits: volume_bits.clone(),
            is_muted: is_muted.clone(),
            eq_params: eq_params.clone(),
            eq_proc: EqProcessor::new(OUTPUT_SAMPLE_RATE as f32),
            played_frames: played_frames.clone(),
            fade_gain: 0.85,
            flush_ring: flush_ring.clone(),
            crossfade_secs_bits: crossfade_secs_bits.clone(),
            duration_ms: duration_ms.clone(),
            position_ms: position_ms.clone(),
        });
        let ctx_ptr = Box::into_raw(ctx);
        let handle = unsafe {
            convx_audio_init(
                OUTPUT_SAMPLE_RATE,
                OUTPUT_CHANNELS,
                audio_output_callback,
                ctx_ptr as *mut c_void,
            )
        };
        if !handle.is_null() {
            unsafe { convx_audio_start(handle); }
        }

        Arc::new(Self {
            rt,
            yt,
            state: Arc::new(Mutex::new(SharedEngineState {
                current_track: None,
                queue: Vec::new(),
                original_queue: Vec::new(),
                current_index: -1,
                is_loading: false,
                is_shuffled: false,
                repeat_mode: RepeatMode::Off,
                quality_badge: "AAC 128k".into(),
                error_message: None,
                waveform_bars: Vec::new(),
                sleep_timer_end: None,
                sleep_end_of_track: false,
                track_ended_flag: false,
                pending_seek_sec: None,
                active_cancel: None,
            })),
            producer: Arc::new(Mutex::new(prod)),
            is_playing,
            volume_bits,
            is_muted,
            speed_bits,
            crossfade_secs_bits,
            position_ms,
            duration_ms,
            played_frames,
            flush_ring,
            eq_params,
            device_handle: Mutex::new(handle as usize),
            cb_ctx_ptr: Mutex::new(ctx_ptr as usize),
            downloads_dir,
        })
    }

    pub fn snapshot(&self) -> PlayerSnapshot {
        let mut st = self.state.lock();
        // Check sleep timer expiration
        if let Some(end) = st.sleep_timer_end {
            if Instant::now() >= end {
                st.sleep_timer_end = None;
                self.is_playing.store(false, Ordering::Relaxed);
            }
        }
        let ended = st.track_ended_flag;
        PlayerSnapshot {
            current_track: st.current_track.clone(),
            queue: st.queue.clone(),
            current_index: st.current_index,
            is_playing: self.is_playing.load(Ordering::Relaxed),
            is_loading: st.is_loading,
            current_time_sec: self.position_ms.load(Ordering::Relaxed) as f64 / 1000.0,
            duration_sec: self.duration_ms.load(Ordering::Relaxed) as f64 / 1000.0,
            volume: f32::from_bits(self.volume_bits.load(Ordering::Relaxed)),
            is_muted: self.is_muted.load(Ordering::Relaxed),
            is_shuffled: st.is_shuffled,
            repeat_mode: st.repeat_mode,
            playback_speed: f32::from_bits(self.speed_bits.load(Ordering::Relaxed)),
            quality_badge: st.quality_badge.clone(),
            error_message: st.error_message.clone(),
            waveform_bars: st.waveform_bars.clone(),
            sleep_timer_end: st.sleep_timer_end,
            sleep_end_of_track: st.sleep_end_of_track,
            track_ended_flag: ended,
        }
    }

    pub fn set_volume(&self, v: f32) {
        self.volume_bits.store(v.clamp(0.0, 1.0).to_bits(), Ordering::Relaxed);
    }

    pub fn toggle_mute(&self) {
        let prev = self.is_muted.load(Ordering::Relaxed);
        self.is_muted.store(!prev, Ordering::Relaxed);
    }

    pub fn set_speed(&self, speed: f32) {
        self.speed_bits.store(speed.clamp(0.5, 2.0).to_bits(), Ordering::Relaxed);
    }

    pub fn set_crossfade(&self, secs: f32) {
        self.crossfade_secs_bits.store(secs.clamp(0.0, 12.0).to_bits(), Ordering::Relaxed);
    }

    pub fn set_sleep_minutes(&self, mins: Option<u64>, end_of_track: bool) {
        let mut st = self.state.lock();
        st.sleep_end_of_track = end_of_track;
        st.sleep_timer_end = mins.map(|m| Instant::now() + Duration::from_secs(m * 60));
    }

    pub fn toggle_play_pause(&self) {
        let has_track = self.state.lock().current_track.is_some();
        if !has_track { return; }
        let prev = self.is_playing.load(Ordering::Relaxed);
        self.is_playing.store(!prev, Ordering::Relaxed);
    }

    pub fn seek(&self, seconds: f64) {
        let dur = self.duration_ms.load(Ordering::Relaxed) as f64 / 1000.0;
        let clamped = seconds.clamp(0.0, dur.max(0.1));
        self.position_ms.store((clamped * 1000.0) as u64, Ordering::Relaxed);
        self.flush_ring.store(true, Ordering::Release);
        self.state.lock().pending_seek_sec = Some(clamped);
    }

    pub fn toggle_shuffle(&self) {
        let mut st = self.state.lock();
        st.is_shuffled = !st.is_shuffled;
        let Some(cur) = st.current_track.clone() else { return };
        if st.is_shuffled {
            st.original_queue = st.queue.clone();
            let mut rest: Vec<Track> = st.queue.iter().filter(|t| t.id != cur.id).cloned().collect();
            use rand::seq::SliceRandom;
            rest.shuffle(&mut rand::thread_rng());
            rest.insert(0, cur);
            st.queue = rest;
            st.current_index = 0;
        } else if !st.original_queue.is_empty() {
            st.queue = st.original_queue.clone();
            st.current_index = st.queue.iter().position(|t| t.id == cur.id).map(|i| i as isize).unwrap_or(0);
        }
    }

    pub fn cycle_repeat(&self) {
        let mut st = self.state.lock();
        st.repeat_mode = st.repeat_mode.next();
    }

    pub fn play_next_in_queue(&self, track: Track) {
        let mut st = self.state.lock();
        if st.queue.is_empty() {
            drop(st);
            return;
        }
        let idx = ((st.current_index + 1).max(0) as usize).min(st.queue.len());
        st.queue.insert(idx, track);
    }

    pub fn add_to_queue(&self, track: Track) {
        let mut st = self.state.lock();
        if !st.queue.iter().any(|t| t.id == track.id) {
            st.queue.push(track);
        }
    }

    pub fn remove_from_queue(&self, idx: usize) {
        let mut st = self.state.lock();
        if idx >= st.queue.len() { return; }
        st.queue.remove(idx);
        if (idx as isize) < st.current_index {
            st.current_index -= 1;
        }
    }

    pub fn clear_up_next(&self) {
        let mut st = self.state.lock();
        if st.current_index >= 0 {
            let keep = (st.current_index + 1) as usize;
            st.queue.truncate(keep);
        }
    }

    pub fn play_track(
        self: &Arc<Self>,
        track: Track,
        context_queue: Option<Vec<Track>>,
        quality: AudioQuality,
        autoplay_radio: bool,
    ) {
        let start_idx;
        {
            let mut st = self.state.lock();
            if let Some(list) = context_queue.filter(|l| !l.is_empty()) {
                st.original_queue = list.clone();
                if st.is_shuffled {
                    let mut rest: Vec<Track> = list.into_iter().filter(|t| t.id != track.id).collect();
                    use rand::seq::SliceRandom;
                    rest.shuffle(&mut rand::thread_rng());
                    rest.insert(0, track.clone());
                    st.queue = rest;
                    start_idx = 0;
                } else {
                    start_idx = list.iter().position(|t| t.id == track.id).unwrap_or(0);
                    st.queue = list;
                }
            } else {
                st.original_queue = vec![track.clone()];
                st.queue = vec![track.clone()];
                start_idx = 0;
                if autoplay_radio && !track.is_local() {
                    self.expand_radio(track.clone());
                }
            }
            st.current_index = start_idx as isize;
        }
        self.start_index(start_idx, quality, autoplay_radio);
    }

    pub fn play_queue(self: &Arc<Self>, tracks: Vec<Track>, start_at: usize, shuffled: bool, quality: AudioQuality, autoplay_radio: bool) {
        if tracks.is_empty() { return; }
        let idx;
        {
            let mut st = self.state.lock();
            st.original_queue = tracks.clone();
            st.is_shuffled = shuffled;
            if shuffled {
                let mut copy = tracks;
                use rand::seq::SliceRandom;
                copy.shuffle(&mut rand::thread_rng());
                st.queue = copy;
                idx = 0;
            } else {
                idx = start_at.min(tracks.len() - 1);
                st.queue = tracks;
            }
            st.current_index = idx as isize;
        }
        self.start_index(idx, quality, autoplay_radio);
    }

    pub fn jump_to_index(self: &Arc<Self>, idx: usize, quality: AudioQuality, autoplay_radio: bool) {
        let len = self.state.lock().queue.len();
        if idx >= len { return; }
        self.state.lock().current_index = idx as isize;
        self.start_index(idx, quality, autoplay_radio);
    }

    pub fn next_track(self: &Arc<Self>, from_auto_end: bool, quality: AudioQuality, autoplay_radio: bool) {
        let action = {
            let mut st = self.state.lock();
            st.track_ended_flag = false;
            if from_auto_end && st.sleep_end_of_track {
                st.sleep_end_of_track = false;
                self.is_playing.store(false, Ordering::Relaxed);
                return;
            }
            if from_auto_end && st.repeat_mode == RepeatMode::One && st.current_index >= 0 {
                Some(st.current_index as usize)
            } else if (st.current_index + 1) < st.queue.len() as isize {
                st.current_index += 1;
                Some(st.current_index as usize)
            } else if st.repeat_mode == RepeatMode::All && !st.queue.is_empty() {
                st.current_index = 0;
                Some(0)
            } else {
                self.is_playing.store(false, Ordering::Relaxed);
                None
            }
        };
        if let Some(idx) = action {
            self.start_index(idx, quality, autoplay_radio);
        }
    }

    pub fn prev_track(self: &Arc<Self>, quality: AudioQuality, autoplay_radio: bool) {
        if self.position_ms.load(Ordering::Relaxed) > 3500 {
            self.seek(0.0);
            return;
        }
        let target = {
            let mut st = self.state.lock();
            if st.current_index > 0 {
                st.current_index -= 1;
                Some(st.current_index as usize)
            } else if st.repeat_mode == RepeatMode::All && !st.queue.is_empty() {
                st.current_index = (st.queue.len() - 1) as isize;
                Some(st.current_index as usize)
            } else {
                None
            }
        };
        if let Some(idx) = target {
            self.start_index(idx, quality, autoplay_radio);
        } else {
            self.seek(0.0);
        }
    }

    fn expand_radio(self: &Arc<Self>, seed: Track) {
        let engine = self.clone();
        let yt = self.yt.clone();
        self.rt.spawn(async move {
            if let Ok((tracks, _)) = yt.fetch_watch_next(&seed.id).await {
                let mut st = engine.state.lock();
                for t in tracks {
                    if !st.queue.iter().any(|x| x.id == t.id) {
                        st.queue.push(t);
                    }
                }
            }
        });
    }

    fn start_index(self: &Arc<Self>, idx: usize, quality: AudioQuality, autoplay_radio: bool) {
        let cancel = Arc::new(AtomicBool::new(false));
        let track = {
            let mut st = self.state.lock();
            if idx >= st.queue.len() { return; }
            if let Some(prev) = st.active_cancel.take() {
                prev.store(true, Ordering::Relaxed);
            }
            st.active_cancel = Some(cancel.clone());
            let t = st.queue[idx].clone();
            st.current_track = Some(t.clone());
            st.is_loading = true;
            st.error_message = None;
            st.track_ended_flag = false;
            st.pending_seek_sec = None;
            st.waveform_bars = generate_waveform(&t.id, 64);
            self.flush_ring.store(true, Ordering::Release);
            self.position_ms.store(0, Ordering::Relaxed);
            self.duration_ms.store(t.duration_seconds.unwrap_or(0) as u64 * 1000, Ordering::Relaxed);
            if idx + 2 >= st.queue.len() && autoplay_radio && !t.is_local() {
                let seed = t.clone();
                let eng = self.clone();
                self.rt.spawn(async move { eng.expand_radio(seed); });
            }
            t
        };

        let engine = self.clone();
        std::thread::Builder::new()
            .name(format!("convx-decode-{}", track.id))
            .spawn(move || {
                engine.decode_loop(track, quality, cancel);
            })
            .ok();
    }

    fn decode_loop(self: Arc<Self>, track: Track, quality: AudioQuality, cancel: Arc<AtomicBool>) {
        // 1. Open local file, offline downloaded m4a, or bounded-range YouTube Music stream
        let offline_path = self.downloads_dir.join(format!("{}.m4a", track.id));
        let (source, hint_ext, badge, fallback_dur): (Box<dyn MediaSource>, String, String, Option<f64>) =
            if let Some(ref local) = track.local_file_path {
                match File::open(local) {
                    Ok(f) => {
                        let ext = std::path::Path::new(local)
                            .extension()
                            .and_then(|e| e.to_str())
                            .unwrap_or("mp3")
                            .to_lowercase();
                        (Box::new(f), ext.clone(), ext.to_uppercase(), track.duration_seconds.map(|d| d as f64))
                    }
                    Err(e) => {
                        self.set_error(&cancel, format!("Cannot open local file: {e}"));
                        return;
                    }
                }
            } else if offline_path.exists() {
                match File::open(&offline_path) {
                    Ok(f) => (Box::new(f), "m4a".into(), "OFFLINE M4A".into(), track.duration_seconds.map(|d| d as f64)),
                    Err(e) => {
                        self.set_error(&cancel, format!("Cannot open offline track: {e}"));
                        return;
                    }
                }
            } else {
                let resolved: ResolvedStream = match self.rt.block_on(self.yt.resolve_audio_stream(&track.id, quality)) {
                    Ok(r) => r,
                    Err(e) => {
                        self.set_error(&cancel, e);
                        return;
                    }
                };
                if cancel.load(Ordering::Relaxed) { return; }
                let ranged = RangedHttpSource::new(
                    self.yt.http_client(),
                    self.rt.clone(),
                    resolved.url,
                    resolved.user_agent,
                    resolved.content_length,
                    cancel.clone(),
                );
                (Box::new(ranged), "m4a".into(), resolved.quality_label, resolved.duration_seconds)
            };

        if cancel.load(Ordering::Relaxed) { return; }

        let mss = MediaSourceStream::new(source, Default::default());
        let mut hint = Hint::new();
        hint.with_extension(&hint_ext);

        let probed = match symphonia::default::get_probe().format(
            &hint,
            mss,
            &FormatOptions::default(),
            &MetadataOptions::default(),
        ) {
            Ok(p) => p,
            Err(e) => {
                self.set_error(&cancel, format!("Audio probe failed: {e}"));
                let yt = self.yt.clone();
                let tid = track.id.clone();
                self.rt.spawn(async move { yt.invalidate_stream(&tid).await; });
                return;
            }
        };

        let mut format = probed.format;
        let Some(audio_track) = format
            .tracks()
            .iter()
            .find(|t| t.codec_params.codec != CODEC_TYPE_NULL)
            .cloned()
        else {
            self.set_error(&cancel, "No supported audio track in stream.".into());
            return;
        };

        let track_id_sym = audio_track.id;
        let codec_params = audio_track.codec_params.clone();
        let src_rate = codec_params.sample_rate.unwrap_or(44_100) as f64;
        let time_base = codec_params.time_base;
        if let Some(n_frames) = codec_params.n_frames {
            let dur_s = n_frames as f64 / src_rate;
            if dur_s > 0.5 {
                self.duration_ms.store((dur_s * 1000.0) as u64, Ordering::Relaxed);
            }
        } else if let Some(d) = fallback_dur {
            self.duration_ms.store((d * 1000.0) as u64, Ordering::Relaxed);
        }

        let mut decoder = match symphonia::default::get_codecs().make(&codec_params, &DecoderOptions::default()) {
            Ok(d) => d,
            Err(e) => {
                self.set_error(&cancel, format!("Decoder error: {e}"));
                return;
            }
        };

        {
            let mut st = self.state.lock();
            if cancel.load(Ordering::Relaxed) { return; }
            st.is_loading = false;
            st.quality_badge = badge;
            st.error_message = None;
        }
        self.is_playing.store(true, Ordering::Relaxed);

        let mut sample_buf: Option<SampleBuffer<f32>> = None;
        let mut resampled: Vec<f32> = Vec::with_capacity(8192);
        let mut frac_pos: f64 = 0.0;
        let mut prev_l: f32 = 0.0;
        let mut prev_r: f32 = 0.0;

        loop {
            if cancel.load(Ordering::Relaxed) {
                return;
            }

            // Handle pending seek instantaneously
            let seek_req = self.state.lock().pending_seek_sec.take();
            if let Some(target_sec) = seek_req {
                let secs = target_sec.floor() as u64;
                let frac = target_sec - target_sec.floor();
                let _ = format.seek(
                    SeekMode::Coarse,
                    SeekTo::Time {
                        time: Time::new(secs, frac),
                        track_id: Some(track_id_sym),
                    },
                );
                decoder.reset();
                frac_pos = 0.0;
            }

            // Pause-aware throttle so we don't spin CPU while paused or when ring buffer is full
            if !self.is_playing.load(Ordering::Relaxed) {
                std::thread::sleep(Duration::from_millis(25));
                continue;
            }
            {
                let prod = self.producer.lock();
                if prod.vacant_len() < 16_384 {
                    drop(prod);
                    std::thread::sleep(Duration::from_millis(12));
                    continue;
                }
            }

            let packet = match format.next_packet() {
                Ok(p) => p,
                Err(SymphoniaError::IoError(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => {
                    // Track finished cleanly!
                    if !cancel.load(Ordering::Relaxed) {
                        self.state.lock().track_ended_flag = true;
                    }
                    return;
                }
                Err(SymphoniaError::ResetRequired) => {
                    decoder.reset();
                    continue;
                }
                Err(_) => {
                    if !cancel.load(Ordering::Relaxed) {
                        self.state.lock().track_ended_flag = true;
                    }
                    return;
                }
            };

            if packet.track_id() != track_id_sym {
                continue;
            }

            if let Some(tb) = time_base {
                let t = tb.calc_time(packet.ts());
                let ms = (t.seconds as f64 + t.frac) * 1000.0;
                self.position_ms.store(ms as u64, Ordering::Relaxed);
            }

            let decoded = match decoder.decode(&packet) {
                Ok(d) => d,
                Err(SymphoniaError::DecodeError(_)) => continue,
                Err(_) => continue,
            };

            let spec = *decoded.spec();
            let ch_count = spec.channels.count().max(1);
            let in_rate = spec.rate as f64;

            let sbuf = sample_buf.get_or_insert_with(|| SampleBuffer::<f32>::new(decoded.capacity() as u64, spec));
            sbuf.copy_interleaved_ref(decoded);
            let raw = sbuf.samples();
            let in_frames = raw.len() / ch_count;
            if in_frames == 0 { continue; }

            // Linear-interpolation resample to OUTPUT_SAMPLE_RATE (48 kHz) * playback_speed
            let speed = f32::from_bits(self.speed_bits.load(Ordering::Relaxed)).clamp(0.5, 2.0) as f64;
            let step = (in_rate * speed) / (OUTPUT_SAMPLE_RATE as f64);

            resampled.clear();
            while frac_pos < in_frames as f64 {
                let idx = frac_pos.floor() as usize;
                let t = (frac_pos - idx as f64) as f32;
                let (l0, r0) = if idx == 0 {
                    (prev_l, prev_r)
                } else {
                    let b = (idx - 1) * ch_count;
                    (raw[b], raw[b + if ch_count > 1 { 1 } else { 0 }])
                };
                let b1 = idx * ch_count;
                let l1 = raw[b1];
                let r1 = raw[b1 + if ch_count > 1 { 1 } else { 0 }];
                resampled.push(l0 + (l1 - l0) * t);
                resampled.push(r0 + (r1 - r0) * t);
                frac_pos += step;
            }
            frac_pos -= in_frames as f64;
            let last_b = (in_frames - 1) * ch_count;
            prev_l = raw[last_b];
            prev_r = raw[last_b + if ch_count > 1 { 1 } else { 0 }];

            // Push into lock-free audio ring buffer
            let mut offset = 0;
            while offset < resampled.len() {
                if cancel.load(Ordering::Relaxed) { return; }
                let pushed = {
                    let mut prod = self.producer.lock();
                    prod.push_slice(&resampled[offset..])
                };
                offset += pushed;
                if offset < resampled.len() {
                    std::thread::sleep(Duration::from_millis(8));
                }
            }
        }
    }

    fn set_error(&self, cancel: &Arc<AtomicBool>, msg: String) {
        if cancel.load(Ordering::Relaxed) { return; }
        let mut st = self.state.lock();
        st.is_loading = false;
        st.error_message = Some(msg);
        self.is_playing.store(false, Ordering::Relaxed);
    }

    /// Headless audio decode test for `--self-test` verification
    pub fn verify_stream_decode(&self, resolved: ResolvedStream) -> Result<usize, String> {
        let cancel = Arc::new(AtomicBool::new(false));
        let ranged = RangedHttpSource::new(
            self.yt.http_client(),
            self.rt.clone(),
            resolved.url,
            resolved.user_agent,
            resolved.content_length,
            cancel,
        );
        let mss = MediaSourceStream::new(Box::new(ranged), Default::default());
        let mut hint = Hint::new();
        hint.with_extension("m4a");
        let probed = symphonia::default::get_probe()
            .format(&hint, mss, &FormatOptions::default(), &MetadataOptions::default())
            .map_err(|e| format!("probe: {e}"))?;
        let mut fmt = probed.format;
        let track = fmt.tracks().iter().find(|t| t.codec_params.codec != CODEC_TYPE_NULL).ok_or("no track")?.clone();
        let mut dec = symphonia::default::get_codecs().make(&track.codec_params, &DecoderOptions::default()).map_err(|e| format!("dec: {e}"))?;
        let mut decoded_samples = 0usize;
        for _ in 0..8 {
            let pkt = fmt.next_packet().map_err(|e| format!("pkt: {e}"))?;
            if pkt.track_id() != track.id { continue; }
            let buf = dec.decode(&pkt).map_err(|e| format!("decode: {e}"))?;
            decoded_samples += buf.frames();
        }
        // Also verify mid-track seeking past YouTube's 1.5 MB window!
        fmt.seek(
            SeekMode::Coarse,
            SeekTo::Time {
                time: Time::new(115, 0.0),
                track_id: Some(track.id),
            },
        )
        .map_err(|e| format!("seek@115s: {e}"))?;
        dec.reset();
        for _ in 0..8 {
            let pkt = fmt.next_packet().map_err(|e| format!("pkt@115s: {e}"))?;
            if pkt.track_id() != track.id { continue; }
            let buf = dec.decode(&pkt).map_err(|e| format!("decode@115s: {e}"))?;
            decoded_samples += buf.frames();
        }
        Ok(decoded_samples)
    }
}

impl Drop for AudioEngine {
    fn drop(&mut self) {
        let h = *self.device_handle.lock() as *mut c_void;
        if !h.is_null() {
            unsafe {
                convx_audio_stop(h);
                convx_audio_destroy(h);
            }
        }
        let p = *self.cb_ctx_ptr.lock() as *mut OutputCallbackCtx;
        if !p.is_null() {
            unsafe { drop(Box::from_raw(p)); }
        }
    }
}

fn generate_waveform(seed: &str, count: usize) -> Vec<f32> {
    let mut h: u64 = 14695981039346656037;
    for b in seed.bytes() {
        h ^= b as u64;
        h = h.wrapping_mul(1099511628211);
    }
    (0..count)
        .map(|i| {
            h ^= h >> 12;
            h ^= h << 25;
            h ^= h >> 27;
            let norm = (h % 1000) as f32 / 1000.0;
            let env = ((i as f32 / count as f32) * std::f32::consts::PI).sin() * 0.45 + 0.55;
            ((0.28 + norm * 0.72) * env).clamp(0.18, 1.0)
        })
        .collect()
}
