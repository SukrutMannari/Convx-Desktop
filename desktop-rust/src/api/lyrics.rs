use crate::api::innertube::InnerTubeClient;
use crate::models::*;
use regex::Regex;
use reqwest::Client;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::RwLock;

// MARK: - Multi-Provider Word-Synced Lyrics Engine (Apple Music TTML -> LyricsPlus -> LRCLIB -> YT Music)

#[derive(Clone)]
pub struct LyricsClient {
    http: Client,
    cache: Arc<RwLock<HashMap<String, LoadedLyrics>>>,
}

impl LyricsClient {
    pub fn new() -> Self {
        let http = Client::builder()
            .timeout(Duration::from_secs(9))
            .user_agent("Convx/2.0 (Rust; https://github.com/cosmictaserdev-creator/Convx)")
            .build()
            .expect("lyrics http");
        Self {
            http,
            cache: Arc::new(RwLock::new(HashMap::new())),
        }
    }

    pub async fn fetch_lyrics(&self, track: &Track, yt: &InnerTubeClient) -> Option<LoadedLyrics> {
        if let Some(hit) = self.cache.read().await.get(&track.id).cloned() {
            return Some(hit);
        }

        let title = clean_query(&track.title);
        let artist = clean_query(track.primary_artist());
        let dur = track.duration_seconds.unwrap_or(0);
        let album = track.album.as_ref().map(|a| a.name.as_str());

        // 1. BetterLyrics (Apple Music TTML with per-word/syllable timestamps!)
        if let Some(lines) = self.fetch_better_lyrics(&title, &artist, dur, album).await {
            if !lines.is_empty() {
                let res = LoadedLyrics {
                    track_id: track.id.clone(),
                    provider: "Apple Music TTML".into(),
                    is_synced: true,
                    is_word_synced: lines.iter().any(|l| !l.words.is_empty()),
                    lines,
                };
                self.cache.write().await.insert(track.id.clone(), res.clone());
                return Some(res);
            }
        }

        // 2. LyricsPlus mirrors
        if let Some(lines) = self.fetch_lyrics_plus(&title, &artist, dur, album).await {
            if !lines.is_empty() {
                let res = LoadedLyrics {
                    track_id: track.id.clone(),
                    provider: "LyricsPlus".into(),
                    is_synced: true,
                    is_word_synced: lines.iter().any(|l| !l.words.is_empty()),
                    lines,
                };
                self.cache.write().await.insert(track.id.clone(), res.clone());
                return Some(res);
            }
        }

        // 3. LRCLIB synced / plain fallback
        if let Some((lines, synced)) = self.fetch_lrclib(&title, &artist, dur).await {
            let res = LoadedLyrics {
                track_id: track.id.clone(),
                provider: "LRCLIB".into(),
                is_synced: synced,
                is_word_synced: false,
                lines,
            };
            self.cache.write().await.insert(track.id.clone(), res.clone());
            return Some(res);
        }

        // 4. YouTube Music native lyrics fallback
        if !track.is_local() {
            if let Some(raw) = yt.fetch_youtube_lyrics(&track.id).await {
                let lines: Vec<LyricLine> = raw
                    .lines()
                    .enumerate()
                    .map(|(i, s)| LyricLine {
                        start_sec: i as f64,
                        end_sec: None,
                        text: s.trim().to_string(),
                        words: vec![],
                        background_text: None,
                        voice_side: VoiceSide::Leading,
                        is_instrumental: false,
                    })
                    .collect();
                if !lines.is_empty() {
                    let res = LoadedLyrics {
                        track_id: track.id.clone(),
                        provider: "YouTube Music".into(),
                        is_synced: false,
                        is_word_synced: false,
                        lines,
                    };
                    self.cache.write().await.insert(track.id.clone(), res.clone());
                    return Some(res);
                }
            }
        }
        None
    }

    async fn fetch_better_lyrics(&self, title: &str, artist: &str, dur: u32, album: Option<&str>) -> Option<Vec<LyricLine>> {
        let mut params = vec![("s", title.to_string()), ("a", artist.to_string())];
        if dur > 0 { params.push(("d", dur.to_string())); }
        if let Some(al) = album { if !al.is_empty() { params.push(("al", al.to_string())); } }

        let resp = self.http.get("https://lyrics-api.boidu.dev/getLyrics").query(&params).send().await.ok()?;
        if !resp.status().is_success() { return None; }
        let json: Value = resp.json().await.ok()?;
        let ttml = json.get("ttml")?.as_str()?;
        let parsed = parse_ttml(ttml);
        if parsed.is_empty() { None } else { Some(with_instrumental_gaps(parsed)) }
    }

    async fn fetch_lyrics_plus(&self, title: &str, artist: &str, dur: u32, album: Option<&str>) -> Option<Vec<LyricLine>> {
        const MIRRORS: &[&str] = &[
            "https://lyricsplus.prjktla.my.id",
            "https://lyricsplus.binimum.org",
            "https://lyricsplus.prjktla.workers.dev",
            "https://lyricsplus-seven.vercel.app",
        ];
        let mut params = vec![("title", title.to_string()), ("artist", artist.to_string())];
        if dur > 0 { params.push(("duration", dur.to_string())); }
        if let Some(al) = album { if !al.is_empty() { params.push(("album", al.to_string())); } }

        for host in MIRRORS {
            let url = format!("{host}/v2/lyrics/get");
            let Ok(resp) = self.http.get(&url).query(&params).send().await else { continue };
            if !resp.status().is_success() { continue; }
            let Ok(json) = resp.json::<Value>().await else { continue };
            let Some(arr) = json.get("lyrics").and_then(|v| v.as_array()) else { continue };
            let mut out = Vec::new();
            for line in arr {
                let Some(t_ms) = line.get("time").and_then(|v| v.as_f64()) else { continue };
                let d_ms = line.get("duration").and_then(|v| v.as_f64());
                let start = t_ms / 1000.0;
                let end = d_ms.filter(|d| *d > 0.0).map(|d| (t_ms + d) / 1000.0);

                let mut words = Vec::new();
                if let Some(syls) = line.get("syllabus").and_then(|v| v.as_array()) {
                    let mut cur = String::new();
                    let mut ws = start;
                    let mut we = start;
                    for s in syls {
                        let Some(txt) = s.get("text").and_then(|v| v.as_str()) else { continue };
                        let Some(st) = s.get("time").and_then(|v| v.as_f64()) else { continue };
                        let sd = s.get("duration").and_then(|v| v.as_f64()).unwrap_or(200.0);
                        if cur.is_empty() { ws = st / 1000.0; }
                        cur.push_str(txt);
                        we = we.max((st + sd) / 1000.0);
                        if txt.ends_with(' ') || txt.ends_with('\n') {
                            let tr = cur.trim();
                            if !tr.is_empty() {
                                words.push(LyricWord { start_sec: ws, end_sec: we.max(ws + 0.08), text: tr.to_string() });
                            }
                            cur.clear();
                        }
                    }
                    let tr = cur.trim();
                    if !tr.is_empty() {
                        words.push(LyricWord { start_sec: ws, end_sec: we.max(ws + 0.08), text: tr.to_string() });
                    }
                }
                let text = if !words.is_empty() {
                    words.iter().map(|w| w.text.as_str()).collect::<Vec<_>>().join(" ")
                } else {
                    line.get("text").and_then(|v| v.as_str()).unwrap_or("").trim().to_string()
                };
                if text.is_empty() { continue; }
                let side = if line.pointer("/element/singer").and_then(|v| v.as_str()).map(|s| s.contains("v2")).unwrap_or(false) {
                    VoiceSide::Trailing
                } else {
                    VoiceSide::Leading
                };
                out.push(LyricLine {
                    start_sec: start,
                    end_sec: end,
                    text,
                    words,
                    background_text: None,
                    voice_side: side,
                    is_instrumental: false,
                });
            }
            if !out.is_empty() { return Some(with_instrumental_gaps(out)); }
        }
        None
    }

    async fn fetch_lrclib(&self, title: &str, artist: &str, dur: u32) -> Option<(Vec<LyricLine>, bool)> {
        let mut params = vec![("track_name", title.to_string()), ("artist_name", artist.to_string())];
        if dur > 0 { params.push(("duration", dur.to_string())); }

        if let Ok(resp) = self.http.get("https://lrclib.net/api/get").query(&params).send().await {
            if resp.status().is_success() {
                if let Ok(json) = resp.json::<Value>().await {
                    if let Some(synced) = json.get("syncedLyrics").and_then(|v| v.as_str()) {
                        let parsed = parse_lrc(synced);
                        if !parsed.is_empty() { return Some((with_instrumental_gaps(parsed), true)); }
                    }
                    if let Some(plain) = json.get("plainLyrics").and_then(|v| v.as_str()) {
                        let lines: Vec<_> = plain.lines().enumerate().map(|(i, l)| LyricLine {
                            start_sec: i as f64,
                            end_sec: None,
                            text: l.to_string(),
                            words: vec![],
                            background_text: None,
                            voice_side: VoiceSide::Leading,
                            is_instrumental: false,
                        }).collect();
                        if !lines.is_empty() { return Some((lines, false)); }
                    }
                }
            }
        }
        None
    }
}

// MARK: - Pure-Rust Apple Music TTML XML Parser (Syllable & Word Level + Duets + Background Vocals)

pub fn parse_ttml(xml: &str) -> Vec<LyricLine> {
    let Ok(doc) = roxmltree::Document::parse(xml) else { return vec![] };
    let mut lines = Vec::new();
    let mut first_agent: Option<String> = None;

    for node in doc.descendants().filter(|n| n.is_element() && n.tag_name().name() == "p") {
        let p_begin = node.attribute("begin").and_then(parse_ttml_time);
        let p_end = node.attribute("end").and_then(parse_ttml_time);
        let agent = node
            .attributes()
            .find(|a| a.name() == "agent")
            .map(|a| a.value().to_string());
        if first_agent.is_none() {
            if let Some(ref a) = agent {
                if !a.is_empty() { first_agent = Some(a.clone()); }
            }
        }
        let side = match (&agent, &first_agent) {
            (Some(a), Some(f)) if a != f => VoiceSide::Trailing,
            _ => VoiceSide::Leading,
        };

        let mut words = Vec::new();
        let mut bg_parts = Vec::new();
        let mut cur_word = String::new();
        let mut cur_start: Option<f64> = None;
        let mut cur_end: Option<f64> = None;

        let flush_word = |words: &mut Vec<LyricWord>, cw: &mut String, cs: &mut Option<f64>, ce: &mut Option<f64>| {
            let trimmed = cw.trim();
            if !trimmed.is_empty() {
                if let Some(s) = *cs {
                    let e = ce.unwrap_or(s + 0.25).max(s + 0.08);
                    words.push(LyricWord { start_sec: s, end_sec: e, text: trimmed.to_string() });
                }
            }
            cw.clear();
            *cs = None;
            *ce = None;
        };

        for child in node.children() {
            if child.is_text() {
                let txt = child.text().unwrap_or("");
                if txt.trim().is_empty() {
                    flush_word(&mut words, &mut cur_word, &mut cur_start, &mut cur_end);
                } else {
                    cur_word.push_str(txt);
                }
            } else if child.is_element() && child.tag_name().name() == "span" {
                let role = child.attributes().find(|a| a.name() == "role").map(|a| a.value()).unwrap_or("");
                if role == "x-translation" || role == "x-roman" {
                    continue;
                }
                if role == "x-bg" {
                    let bg_text: String = child.descendants().filter_map(|d| d.text()).collect();
                    let tr = bg_text.trim();
                    if !tr.is_empty() { bg_parts.push(tr.to_string()); }
                    continue;
                }
                let sb = child.attribute("begin").and_then(parse_ttml_time);
                let se = child.attribute("end").and_then(parse_ttml_time);
                let span_text: String = child.descendants().filter_map(|d| d.text()).collect();
                if sb.is_some() {
                    if span_text.starts_with(char::is_whitespace) {
                        flush_word(&mut words, &mut cur_word, &mut cur_start, &mut cur_end);
                    }
                    if cur_start.is_none() { cur_start = sb; }
                    if let Some(e) = se { cur_end = Some(cur_end.map_or(e, |prev| prev.max(e))); }
                    cur_word.push_str(span_text.trim_matches('\n'));
                    if span_text.ends_with(char::is_whitespace) {
                        flush_word(&mut words, &mut cur_word, &mut cur_start, &mut cur_end);
                    }
                }
            }
        }
        flush_word(&mut words, &mut cur_word, &mut cur_start, &mut cur_end);

        let bg_text = if bg_parts.is_empty() { None } else { Some(bg_parts.join(" ")) };

        if !words.is_empty() {
            let start = p_begin.unwrap_or(words[0].start_sec).min(words[0].start_sec);
            let end = p_end.unwrap_or(words.last().unwrap().end_sec).max(words.last().unwrap().end_sec);
            let text = words.iter().map(|w| w.text.as_str()).collect::<Vec<_>>().join(" ");
            lines.push(LyricLine {
                start_sec: start,
                end_sec: Some(end),
                text,
                words,
                background_text: bg_text,
                voice_side: side,
                is_instrumental: false,
            });
        } else if let Some(b) = p_begin {
            let bare: String = node.children().filter_map(|c| c.text()).collect();
            let tr = bare.split_whitespace().collect::<Vec<_>>().join(" ");
            if !tr.is_empty() {
                lines.push(LyricLine {
                    start_sec: b,
                    end_sec: p_end,
                    text: tr,
                    words: vec![],
                    background_text: bg_text,
                    voice_side: side,
                    is_instrumental: false,
                });
            }
        }
    }
    lines
}

fn parse_ttml_time(raw: &str) -> Option<f64> {
    let s = raw.trim();
    if let Some(ms) = s.strip_suffix("ms") { return ms.parse::<f64>().ok().map(|v| v / 1000.0); }
    if let Some(sec) = s.strip_suffix('s') { return sec.parse::<f64>().ok(); }
    let parts: Vec<f64> = s.split(':').filter_map(|p| p.parse().ok()).collect();
    match parts.as_slice() {
        [sec] => Some(*sec),
        [m, sec] => Some(m * 60.0 + sec),
        [h, m, sec] => Some(h * 3600.0 + m * 60.0 + sec),
        _ => None,
    }
}

fn parse_lrc(lrc: &str) -> Vec<LyricLine> {
    let Ok(re) = Regex::new(r"\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]") else { return vec![] };
    let mut entries = Vec::new();
    for line in lrc.lines() {
        let matches: Vec<_> = re.captures_iter(line).collect();
        if matches.is_empty() { continue; }
        let last_end = matches.last().unwrap().get(0).unwrap().end();
        let text = line[last_end..].trim();
        if text.is_empty() { continue; }
        for m in matches {
            let min: f64 = m[1].parse().unwrap_or(0.0);
            let sec: f64 = m[2].parse().unwrap_or(0.0);
            let frac: f64 = m.get(3).map(|f| {
                let s = f.as_str();
                let v: f64 = s.parse().unwrap_or(0.0);
                match s.len() { 2 => v / 100.0, 3 => v / 1000.0, _ => v / 10.0 }
            }).unwrap_or(0.0);
            entries.push((min * 60.0 + sec + frac, text.to_string()));
        }
    }
    entries.sort_by(|a, b| a.0.total_cmp(&b.0));
    entries.iter().enumerate().map(|(i, (t, txt))| {
        let next = entries.get(i + 1).map(|x| x.0).unwrap_or(*t + 4.0);
        LyricLine {
            start_sec: *t,
            end_sec: Some(next),
            text: txt.clone(),
            words: vec![],
            background_text: None,
            voice_side: VoiceSide::Leading,
            is_instrumental: false,
        }
    }).collect()
}

fn with_instrumental_gaps(mut lines: Vec<LyricLine>) -> Vec<LyricLine> {
    if lines.is_empty() { return lines; }
    lines.sort_by(|a, b| a.start_sec.total_cmp(&b.start_sec));
    let mut out = Vec::with_capacity(lines.len() + 4);
    if lines[0].start_sec >= 5.5 {
        out.push(LyricLine {
            start_sec: 0.5,
            end_sec: Some(lines[0].start_sec - 0.3),
            text: "•••".into(),
            words: vec![],
            background_text: None,
            voice_side: VoiceSide::Leading,
            is_instrumental: true,
        });
    }
    for i in 0..lines.len() {
        let cur = lines[i].clone();
        let cur_end = cur.words.last().map(|w| w.end_sec).or(cur.end_sec).unwrap_or(cur.start_sec + 3.0);
        out.push(cur);
        if let Some(next) = lines.get(i + 1) {
            if next.start_sec - cur_end >= 5.0 {
                out.push(LyricLine {
                    start_sec: cur_end + 0.4,
                    end_sec: Some(next.start_sec - 0.3),
                    text: "•••".into(),
                    words: vec![],
                    background_text: None,
                    voice_side: VoiceSide::Leading,
                    is_instrumental: true,
                });
            }
        }
    }
    out
}

fn clean_query(raw: &str) -> String {
    let re = Regex::new(r"(?i)\((?:from|feat\.?|ft\.?|official|lyrical|video|audio|remix|live|visualizer)[^)]*\)|\[[^\]]*\]|\b(?:official\s+(?:video|audio|music\s+video|lyric\s+video))\b").unwrap();
    let s = re.replace_all(raw, " ");
    let s = s.split(" | ").next().unwrap_or(&s).replace(" - Topic", "");
    let clean = s.split_whitespace().collect::<Vec<_>>().join(" ");
    if clean.is_empty() { raw.to_string() } else { clean }
}
