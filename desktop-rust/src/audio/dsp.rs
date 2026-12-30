use crate::models::EQ_FREQS;
use parking_lot::Mutex;
use std::sync::Arc;

// MARK: - Real-Time 10-Band Peaking Biquad Equalizer + Preamp + Soft-Clip Limiter

#[derive(Clone)]
pub struct EqParams {
    pub enabled: bool,
    pub preamp_db: f32,
    pub bands_db: [f32; 10],
    pub generation: u64,
}

impl Default for EqParams {
    fn default() -> Self {
        Self {
            enabled: false,
            preamp_db: 0.0,
            bands_db: [0.0; 10],
            generation: 0,
        }
    }
}

#[derive(Clone)]
pub struct SharedEqParams {
    inner: Arc<Mutex<EqParams>>,
}

impl SharedEqParams {
    pub fn new() -> Self {
        Self { inner: Arc::new(Mutex::new(EqParams::default())) }
    }

    pub fn update(&self, enabled: bool, preamp_db: f32, bands_db: [f32; 10]) {
        let mut g = self.inner.lock();
        g.enabled = enabled;
        g.preamp_db = preamp_db.clamp(-12.0, 12.0);
        for i in 0..10 {
            g.bands_db[i] = bands_db[i].clamp(-12.0, 12.0);
        }
        g.generation = g.generation.wrapping_add(1);
    }

    pub fn snapshot(&self) -> EqParams {
        self.inner.lock().clone()
    }
}

#[derive(Clone, Copy, Default)]
struct Biquad {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
    z1: [f32; 2],
    z2: [f32; 2],
}

impl Biquad {
    fn configure_peaking(&mut self, freq: f32, sample_rate: f32, q: f32, gain_db: f32) {
        if gain_db.abs() < 0.05 || freq >= sample_rate * 0.48 {
            self.b0 = 1.0;
            self.b1 = 0.0;
            self.b2 = 0.0;
            self.a1 = 0.0;
            self.a2 = 0.0;
            return;
        }
        let a = 10.0_f32.powf(gain_db / 40.0);
        let w0 = 2.0 * std::f32::consts::PI * freq / sample_rate;
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);

        let inv_a0 = 1.0 / (1.0 + alpha / a);
        self.b0 = (1.0 + alpha * a) * inv_a0;
        self.b1 = (-2.0 * cos_w0) * inv_a0;
        self.b2 = (1.0 - alpha * a) * inv_a0;
        self.a1 = (-2.0 * cos_w0) * inv_a0;
        self.a2 = (1.0 - alpha / a) * inv_a0;
    }

    #[inline(always)]
    fn process(&mut self, x: f32, ch: usize) -> f32 {
        let y = self.b0 * x + self.z1[ch];
        self.z1[ch] = self.b1 * x - self.a1 * y + self.z2[ch];
        self.z2[ch] = self.b2 * x - self.a2 * y;
        y
    }
}

pub struct EqProcessor {
    sample_rate: f32,
    last_gen: u64,
    enabled: bool,
    preamp: f32,
    bands: [Biquad; 10],
}

impl EqProcessor {
    pub fn new(sample_rate: f32) -> Self {
        let mut s = Self {
            sample_rate: sample_rate.max(8000.0),
            last_gen: u64::MAX,
            enabled: false,
            preamp: 1.0,
            bands: [Biquad::default(); 10],
        };
        for b in &mut s.bands { b.b0 = 1.0; }
        s
    }

    pub fn sync(&mut self, shared: &SharedEqParams) {
        let snap = shared.snapshot();
        if snap.generation == self.last_gen {
            return;
        }
        self.last_gen = snap.generation;
        self.enabled = snap.enabled;
        self.preamp = 10.0_f32.powf(snap.preamp_db / 20.0);
        for i in 0..10 {
            self.bands[i].configure_peaking(EQ_FREQS[i], self.sample_rate, 1.41, snap.bands_db[i]);
        }
    }

    #[inline]
    pub fn process_stereo_interleaved(&mut self, samples: &mut [f32]) {
        if !self.enabled {
            return;
        }
        let preamp = self.preamp;
        for frame in samples.chunks_exact_mut(2) {
            for ch in 0..2 {
                let mut x = frame[ch] * preamp;
                for b in &mut self.bands {
                    x = b.process(x, ch);
                }
                if x > 0.98 {
                    x = 0.98 + 0.02 * ((x - 0.98) * 10.0).tanh();
                } else if x < -0.98 {
                    x = -0.98 + 0.02 * ((x + 0.98) * 10.0).tanh();
                }
                frame[ch] = x;
            }
        }
    }
}
