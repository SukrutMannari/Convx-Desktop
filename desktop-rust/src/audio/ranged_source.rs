use parking_lot::Mutex;
use reqwest::Client;
use std::collections::{HashMap, VecDeque};
use std::io::{self, Read, Seek, SeekFrom};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use symphonia::core::io::MediaSource;
use tokio::runtime::Handle;

// MARK: - Bounded-Range Block-Cached HTTP MediaSource for Symphonia
// Fetches googlevideo.com in 512 KB bounded Range chunks (zero 403s!) with an LRU block cache for instant seeking.

const BLOCK_SIZE: u64 = 512 * 1024;
const MAX_CACHED_BLOCKS: usize = 16; // 8 MB hot cache

pub struct RangedHttpSource {
    http: Client,
    rt: Handle,
    url: String,
    user_agent: String,
    total_len: u64,
    pos: u64,
    cancelled: Arc<AtomicBool>,
    cache: Mutex<(HashMap<u64, Vec<u8>>, VecDeque<u64>)>,
}

impl RangedHttpSource {
    pub fn new(
        http: Client,
        rt: Handle,
        url: String,
        user_agent: String,
        total_len: u64,
        cancelled: Arc<AtomicBool>,
    ) -> Self {
        Self {
            http,
            rt,
            url,
            user_agent,
            total_len,
            pos: 0,
            cancelled,
            cache: Mutex::new((HashMap::new(), VecDeque::new())),
        }
    }

    fn fetch_block(&self, block_idx: u64) -> io::Result<Vec<u8>> {
        {
            let guard = self.cache.lock();
            if let Some(data) = guard.0.get(&block_idx) {
                return Ok(data.clone());
            }
        }
        if self.cancelled.load(Ordering::Relaxed) {
            return Err(io::Error::new(io::ErrorKind::Interrupted, "Stream cancelled"));
        }

        let start = block_idx * BLOCK_SIZE;
        if start >= self.total_len {
            return Ok(Vec::new());
        }
        let end = (start + BLOCK_SIZE - 1).min(self.total_len - 1);
        let range_hdr = format!("bytes={start}-{end}");
        let url = self.url.clone();
        let ua = self.user_agent.clone();
        let http = self.http.clone();
        let cancelled = self.cancelled.clone();

        let bytes = self.rt.block_on(async move {
            let mut last_err = String::from("range fetch failed");
            for attempt in 0..3u64 {
                if cancelled.load(Ordering::Relaxed) {
                    return Err(io::Error::new(io::ErrorKind::Interrupted, "cancelled"));
                }
                let res = http
                    .get(&url)
                    .header("User-Agent", &ua)
                    .header("Accept-Encoding", "identity")
                    .header("Range", &range_hdr)
                    .send()
                    .await;
                match res {
                    Ok(resp) => {
                        let code = resp.status().as_u16();
                        if code == 206 || code == 200 {
                            match resp.bytes().await {
                                Ok(b) => return Ok(b.to_vec()),
                                Err(e) => last_err = e.to_string(),
                            }
                        } else {
                            last_err = format!("HTTP {code}");
                            if code == 403 || code == 404 {
                                break;
                            }
                        }
                    }
                    Err(e) => last_err = e.to_string(),
                }
                tokio::time::sleep(std::time::Duration::from_millis(200 * (attempt + 1))).await;
            }
            Err(io::Error::new(io::ErrorKind::Other, last_err))
        })?;

        {
            let mut guard = self.cache.lock();
            if !guard.0.contains_key(&block_idx) {
                if guard.1.len() >= MAX_CACHED_BLOCKS {
                    if let Some(evict) = guard.1.pop_front() {
                        // Keep block 0 (moov header) pinned whenever possible
                        if evict == 0 {
                            guard.1.push_back(0);
                            if let Some(evict2) = guard.1.pop_front() {
                                guard.0.remove(&evict2);
                            }
                        } else {
                            guard.0.remove(&evict);
                        }
                    }
                }
                guard.0.insert(block_idx, bytes.clone());
                guard.1.push_back(block_idx);
            }
        }

        Ok(bytes)
    }
}

impl Read for RangedHttpSource {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.cancelled.load(Ordering::Relaxed) {
            return Err(io::Error::new(io::ErrorKind::Interrupted, "cancelled"));
        }
        if self.pos >= self.total_len || buf.is_empty() {
            return Ok(0);
        }
        let block_idx = self.pos / BLOCK_SIZE;
        let offset_in_block = (self.pos % BLOCK_SIZE) as usize;
        let block = self.fetch_block(block_idx)?;
        if offset_in_block >= block.len() {
            return Ok(0);
        }
        let avail = block.len() - offset_in_block;
        let to_copy = avail.min(buf.len());
        buf[..to_copy].copy_from_slice(&block[offset_in_block..offset_in_block + to_copy]);
        self.pos += to_copy as u64;
        Ok(to_copy)
    }
}

impl Seek for RangedHttpSource {
    fn seek(&mut self, pos: SeekFrom) -> io::Result<u64> {
        let new_pos: i64 = match pos {
            SeekFrom::Start(n) => n as i64,
            SeekFrom::End(n) => self.total_len as i64 + n,
            SeekFrom::Current(n) => self.pos as i64 + n,
        };
        if new_pos < 0 {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "negative seek"));
        }
        self.pos = (new_pos as u64).min(self.total_len);
        Ok(self.pos)
    }
}

impl MediaSource for RangedHttpSource {
    fn is_seekable(&self) -> bool {
        true
    }

    fn byte_len(&self) -> Option<u64> {
        Some(self.total_len)
    }
}
