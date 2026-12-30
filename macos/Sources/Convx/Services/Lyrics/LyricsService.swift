import Foundation

// MARK: - Synced Word/Syllable Lyrics Models (Ported from Convx BitChord/TtmlLyrics)

public enum LyricVoiceSide: Sendable, Hashable {
    case leading
    case trailing
}

public struct LyricWord: Identifiable, Hashable, Sendable {
    public let id: String
    public let startTime: Double
    public let endTime: Double
    public let text: String

    public init(startTime: Double, endTime: Double, text: String, index: Int = 0) {
        self.id = "\(startTime)-\(index)-\(text)"
        self.startTime = startTime
        self.endTime = max(endTime, startTime + 0.08)
        self.text = text
    }
}

public struct LyricLine: Identifiable, Hashable, Sendable {
    public let id: String
    public let startTime: Double
    public let endTime: Double?
    public let text: String
    public let words: [LyricWord]
    public let backgroundText: String?
    public let voiceSide: LyricVoiceSide
    public let isInstrumental: Bool

    public init(
        index: Int,
        startTime: Double,
        endTime: Double? = nil,
        text: String,
        words: [LyricWord] = [],
        backgroundText: String? = nil,
        voiceSide: LyricVoiceSide = .leading,
        isInstrumental: Bool = false
    ) {
        self.id = "\(index)-\(Int(startTime * 1000))"
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.words = words
        self.backgroundText = backgroundText
        self.voiceSide = voiceSide
        self.isInstrumental = isInstrumental
    }

    public var isWordSynced: Bool { !words.isEmpty }
}

public struct LoadedLyrics: Sendable {
    public let trackId: String
    public let providerName: String
    public let isSynced: Bool
    public let isWordSynced: Bool
    public let lines: [LyricLine]
}

// MARK: - Multi-Provider Lyrics Engine (BetterLyrics TTML -> LyricsPlus -> LRCLIB -> YouTube Music)

public actor LyricsService {
    public static let shared = LyricsService()

    private let session: URLSession
    private var cache: [String: LoadedLyrics] = [:]
    private let lyricsPlusMirrors = [
        "https://lyricsplus.prjktla.my.id",
        "https://lyricsplus.binimum.org",
        "https://lyricsplus.prjktla.workers.dev",
        "https://lyricsplus-seven.vercel.app"
    ]

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: cfg)
    }

    public func fetchLyrics(for track: Track, forceRefresh: Bool = false) async -> LoadedLyrics? {
        if !forceRefresh, let cached = cache[track.id] {
            return cached
        }

        let cleanTitle = Self.cleanQuery(track.title)
        let cleanArtist = Self.cleanQuery(track.primaryArtistName)
        let durationSec = track.durationSeconds ?? 0
        let album = track.album?.name

        // 1. BetterLyrics (Apple Music TTML with per-word/syllable timestamps!)
        if let lines = await fetchBetterLyrics(title: cleanTitle, artist: cleanArtist, durationSec: durationSec, album: album),
           !lines.isEmpty {
            let result = LoadedLyrics(
                trackId: track.id,
                providerName: "Apple Music TTML",
                isSynced: true,
                isWordSynced: lines.contains(where: \.isWordSynced),
                lines: lines
            )
            cache[track.id] = result
            return result
        }

        // 2. LyricsPlus mirrors (Apple Music / Musixmatch syllable JSON)
        if let lines = await fetchLyricsPlus(title: cleanTitle, artist: cleanArtist, durationSec: durationSec, album: album),
           !lines.isEmpty {
            let result = LoadedLyrics(
                trackId: track.id,
                providerName: "LyricsPlus",
                isSynced: true,
                isWordSynced: lines.contains(where: \.isWordSynced),
                lines: lines
            )
            cache[track.id] = result
            return result
        }

        // 3. LRCLIB (Synced LRC / Plain fallback)
        if let lrcResult = await fetchLrcLib(title: cleanTitle, artist: cleanArtist, durationSec: durationSec) {
            let result = LoadedLyrics(
                trackId: track.id,
                providerName: "LRCLIB",
                isSynced: lrcResult.isSynced,
                isWordSynced: false,
                lines: lrcResult.lines
            )
            cache[track.id] = result
            return result
        }

        // 4. YouTube Music native lyrics fallback
        if !track.isLocal, let ytPlain = await InnerTubeClient.shared.fetchYouTubeLyrics(videoId: track.id) {
            let plainLines = ytPlain.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .enumerated()
                .map { idx, txt in
                    LyricLine(index: idx, startTime: Double(idx), text: txt)
                }
            if !plainLines.isEmpty {
                let result = LoadedLyrics(
                    trackId: track.id,
                    providerName: "YouTube Music",
                    isSynced: false,
                    isWordSynced: false,
                    lines: plainLines
                )
                cache[track.id] = result
                return result
            }
        }

        return nil
    }

    // MARK: - Provider 1: BetterLyrics (Apple Music TTML)

    private func fetchBetterLyrics(title: String, artist: String, durationSec: Int, album: String?) async -> [LyricLine]? {
        var comps = URLComponents(string: "https://lyrics-api.boidu.dev/getLyrics")!
        var items = [
            URLQueryItem(name: "s", value: title),
            URLQueryItem(name: "a", value: artist)
        ]
        if durationSec > 0 { items.append(URLQueryItem(name: "d", value: "\(durationSec)")) }
        if let album, !album.isEmpty { items.append(URLQueryItem(name: "al", value: album)) }
        comps.queryItems = items

        guard let url = comps.url, let data = await httpGet(url) else { return nil }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ttml = obj["ttml"] as? String, !ttml.isEmpty else { return nil }
        let parsed = TTMLParser.parse(ttml)
        return parsed.isEmpty ? nil : parsed
    }

    // MARK: - Provider 2: LyricsPlus Mirrors

    private func fetchLyricsPlus(title: String, artist: String, durationSec: Int, album: String?) async -> [LyricLine]? {
        for host in lyricsPlusMirrors {
            var comps = URLComponents(string: "\(host)/v2/lyrics/get")!
            var items = [
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "artist", value: artist)
            ]
            if durationSec > 0 { items.append(URLQueryItem(name: "duration", value: "\(durationSec)")) }
            if let album, !album.isEmpty { items.append(URLQueryItem(name: "album", value: album)) }
            comps.queryItems = items

            guard let url = comps.url, let data = await httpGet(url) else { continue }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawLines = json["lyrics"] as? [[String: Any]], !rawLines.isEmpty else { continue }

            var result: [LyricLine] = []
            for (idx, lineObj) in rawLines.enumerated() {
                guard let timeMs = (lineObj["time"] as? NSNumber)?.doubleValue else { continue }
                let durMs = (lineObj["duration"] as? NSNumber)?.doubleValue
                let startSec = timeMs / 1000.0
                let endSec = durMs.map { ($0 > 0 ? (timeMs + $0) / 1000.0 : startSec + 3.0) }

                var words: [LyricWord] = []
                if let syllabus = lineObj["syllabus"] as? [[String: Any]], !syllabus.isEmpty {
                    var currentWord = ""
                    var wStart = startSec
                    var wEnd = startSec
                    var wordIdx = 0
                    for syl in syllabus {
                        guard let txt = syl["text"] as? String,
                              let sTime = (syl["time"] as? NSNumber)?.doubleValue else { continue }
                        let sDur = (syl["duration"] as? NSNumber)?.doubleValue ?? 200.0
                        let sStart = sTime / 1000.0
                        let sEnd = (sTime + sDur) / 1000.0

                        if currentWord.isEmpty { wStart = sStart }
                        currentWord += txt
                        wEnd = max(wEnd, sEnd)

                        if txt.hasSuffix(" ") || txt.hasSuffix("\n") {
                            let trimmed = currentWord.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                words.append(LyricWord(startTime: wStart, endTime: wEnd, text: trimmed, index: wordIdx))
                                wordIdx += 1
                            }
                            currentWord = ""
                        }
                    }
                    let leftover = currentWord.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !leftover.isEmpty {
                        words.append(LyricWord(startTime: wStart, endTime: wEnd, text: leftover, index: wordIdx))
                    }
                }

                let text = !words.isEmpty ? words.map(\.text).joined(separator: " ") : ((lineObj["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                guard !text.isEmpty else { continue }

                var side: LyricVoiceSide = .leading
                if let elem = lineObj["element"] as? [String: Any],
                   let singer = elem["singer"] as? String,
                   singer.lowercased().contains("v2") || singer.lowercased().contains("opposite") {
                    side = .trailing
                }
                result.append(LyricLine(index: idx, startTime: startSec, endTime: endSec, text: text, words: words, voiceSide: side))
            }
            if !result.isEmpty {
                return Self.withInstrumentalGaps(result)
            }
        }
        return nil
    }

    // MARK: - Provider 3: LRCLIB

    private func fetchLrcLib(title: String, artist: String, durationSec: Int) async -> (lines: [LyricLine], isSynced: Bool)? {
        // Exact endpoint
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if durationSec > 0 { items.append(URLQueryItem(name: "duration", value: "\(durationSec)")) }
        comps.queryItems = items

        if let url = comps.url, let data = await httpGet(url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let synced = obj["syncedLyrics"] as? String, !synced.isEmpty {
                let parsed = LRCParser.parse(synced)
                if !parsed.isEmpty { return (Self.withInstrumentalGaps(parsed), true) }
            }
            if let plain = obj["plainLyrics"] as? String, !plain.isEmpty {
                let lines = plain.components(separatedBy: .newlines).enumerated().map { LyricLine(index: $0, startTime: Double($0), text: $1) }
                return (lines, false)
            }
        }

        // Fuzzy search fallback
        var searchComps = URLComponents(string: "https://lrclib.net/api/search")!
        searchComps.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        guard let url = searchComps.url, let data = await httpGet(url),
              let hits = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }

        let syncedHits = hits.filter { ($0["syncedLyrics"] as? String)?.isEmpty == false }
        let best = syncedHits.min { a, b in
            let da = abs(((a["duration"] as? Double) ?? 0) - Double(durationSec))
            let db = abs(((b["duration"] as? Double) ?? 0) - Double(durationSec))
            return da < db
        }
        if let synced = best?["syncedLyrics"] as? String {
            let parsed = LRCParser.parse(synced)
            if !parsed.isEmpty { return (Self.withInstrumentalGaps(parsed), true) }
        }
        return nil
    }

    private func httpGet(_ url: URL) async -> Data? {
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Convx/2.0 (macOS; https://github.com/cosmictaserdev-creator/Convx)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            return data
        } catch {
            return nil
        }
    }

    public static func withInstrumentalGaps(_ lines: [LyricLine]) -> [LyricLine] {
        guard !lines.isEmpty else { return [] }
        var out: [LyricLine] = []
        let sorted = lines.sorted { $0.startTime < $1.startTime }

        if let first = sorted.first, first.startTime >= 5.5 {
            out.append(LyricLine(index: -1, startTime: 0.5, endTime: first.startTime - 0.3, text: "•••", isInstrumental: true))
        }

        for i in 0..<sorted.count {
            let cur = sorted[i]
            out.append(cur)
            if i + 1 < sorted.count {
                let next = sorted[i + 1]
                let curEnd = cur.words.last?.endTime ?? cur.endTime ?? (cur.startTime + 3.0)
                if next.startTime - curEnd >= 5.0 {
                    out.append(LyricLine(
                        index: 10000 + i,
                        startTime: curEnd + 0.4,
                        endTime: next.startTime - 0.3,
                        text: "•••",
                        isInstrumental: true
                    ))
                }
            }
        }
        return out
    }

    private static func cleanQuery(_ raw: String) -> String {
        let pattern = #"\((?:from|feat\.?|ft\.?|official|lyrical|video|audio|remix|live|visualizer)[^)]*\)|\[[^\]]*\]|\b(?:official\s+(?:video|audio|music\s+video|lyric\s+video))\b"#
        var s = raw
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        }
        s = s.components(separatedBy: " | ").first ?? s
        s = s.replacingOccurrences(of: " - Topic", with: "", options: .caseInsensitive)
        let collapsed = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? raw : collapsed
    }
}

// MARK: - Apple Music TTML XML Parser (Word & Syllable Level + Duets + Background Vocals)

private final class TTMLParser: NSObject, XMLParserDelegate {
    struct SpanPiece {
        let text: String
        let begin: Double?
        let end: Double?
        let isBackground: Bool
    }

    private var lines: [LyricLine] = []
    private var inParagraph = false
    private var pBegin: Double?
    private var pEnd: Double?
    private var pAgent: String?
    private var firstAgent: String?
    private var pieces: [SpanPiece] = []

    private var spanDepth = 0
    private var skipDepth = 0
    private var bgDepth = 0
    private var currentSpanBegin: Double?
    private var currentSpanEnd: Double?
    private var currentBuffer = ""

    static func parse(_ xmlString: String) -> [LyricLine] {
        guard let data = xmlString.data(using: .utf8) else { return [] }
        let parser = TTMLParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.shouldProcessNamespaces = false
        xml.parse()
        return LyricsService.withInstrumentalGaps(parser.lines)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()

        if skipDepth > 0 {
            skipDepth += 1
            return
        }

        if local == "p" {
            inParagraph = true
            pBegin = Self.parseTime(attributes["begin"])
            pEnd = Self.parseTime(attributes["end"])
            pAgent = attributes["ttm:agent"] ?? attributes["agent"]
            if firstAgent == nil, let a = pAgent, !a.isEmpty { firstAgent = a }
            pieces = []
            currentBuffer = ""
            spanDepth = 0
            bgDepth = 0
        } else if inParagraph && local == "span" {
            let role = attributes["ttm:role"] ?? attributes["role"] ?? ""
            if role == "x-translation" || role == "x-roman" {
                skipDepth = 1
                return
            }
            if !currentBuffer.isEmpty && spanDepth == 0 {
                pieces.append(SpanPiece(text: currentBuffer, begin: nil, end: nil, isBackground: bgDepth > 0))
                currentBuffer = ""
            }
            spanDepth += 1
            if role == "x-bg" { bgDepth += 1 }
            if let b = Self.parseTime(attributes["begin"]) { currentSpanBegin = b }
            if let e = Self.parseTime(attributes["end"]) { currentSpanEnd = e }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inParagraph && skipDepth == 0 else { return }
        currentBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()

        if skipDepth > 0 {
            skipDepth -= 1
            return
        }

        if inParagraph && local == "span" {
            if !currentBuffer.isEmpty {
                pieces.append(SpanPiece(text: currentBuffer, begin: currentSpanBegin, end: currentSpanEnd, isBackground: bgDepth > 0))
                currentBuffer = ""
            }
            spanDepth = max(0, spanDepth - 1)
            if spanDepth == 0 {
                currentSpanBegin = nil
                currentSpanEnd = nil
                bgDepth = 0
            } else if bgDepth > 0 {
                bgDepth = max(0, bgDepth - 1)
            }
        } else if local == "p" && inParagraph {
            if !currentBuffer.isEmpty {
                pieces.append(SpanPiece(text: currentBuffer, begin: nil, end: nil, isBackground: false))
                currentBuffer = ""
            }
            flushParagraph()
            inParagraph = false
        }
    }

    private func flushParagraph() {
        let leadPieces = pieces.filter { !$0.isBackground }
        let bgPieces = pieces.filter { $0.isBackground }
        let words = mergePiecesIntoWords(leadPieces)
        let bgTextRaw = bgPieces.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let bgText = bgTextRaw.isEmpty ? nil : bgTextRaw

        let side: LyricVoiceSide = {
            guard let a = pAgent, let first = firstAgent, a != first else { return .leading }
            return .trailing
        }()

        if !words.isEmpty {
            let start = min(pBegin ?? words[0].startTime, words[0].startTime)
            let end = max(pEnd ?? words.last!.endTime, words.last!.endTime)
            let lineText = words.map(\.text).joined(separator: " ")
            lines.append(LyricLine(
                index: lines.count,
                startTime: start,
                endTime: end,
                text: lineText,
                words: words,
                backgroundText: bgText,
                voiceSide: side
            ))
        } else if let begin = pBegin {
            let bareText = leadPieces.map(\.text).joined().replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            if !bareText.isEmpty {
                lines.append(LyricLine(
                    index: lines.count,
                    startTime: begin,
                    endTime: pEnd,
                    text: bareText,
                    backgroundText: bgText,
                    voiceSide: side
                ))
            }
        }
    }

    private func mergePiecesIntoWords(_ pieces: [SpanPiece]) -> [LyricWord] {
        var words: [LyricWord] = []
        var curText = ""
        var curStart: Double?
        var curEnd: Double?

        func emit() {
            let trimmed = curText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let s = curStart {
                words.append(LyricWord(startTime: s, endTime: curEnd ?? (s + 0.25), text: trimmed, index: words.count))
            }
            curText = ""
            curStart = nil
            curEnd = nil
        }

        for piece in pieces {
            if piece.begin == nil {
                if piece.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emit()
                } else {
                    curText += piece.text
                }
            } else {
                let startsWithSpace = piece.text.first?.isWhitespace == true
                let endsWithSpace = piece.text.last?.isWhitespace == true
                if startsWithSpace { emit() }
                if curStart == nil { curStart = piece.begin }
                if let e = piece.end { curEnd = max(curEnd ?? e, e) }
                curText += piece.text.trimmingCharacters(in: .newlines)
                if endsWithSpace { emit() }
            }
        }
        emit()
        return words
    }

    private static func parseTime(_ raw: String?) -> Double? {
        guard let s = raw?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasSuffix("ms"), let ms = Double(s.dropLast(2)) { return ms / 1000.0 }
        if s.hasSuffix("s"), let sec = Double(s.dropLast(1)) { return sec }
        let parts = s.split(separator: ":")
        if parts.count == 1, let v = Double(parts[0]) { return v }
        if parts.count == 2, let m = Double(parts[0]), let sec = Double(parts[1]) { return m * 60 + sec }
        if parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let sec = Double(parts[2]) { return h * 3600 + m * 60 + sec }
        return nil
    }
}

// MARK: - LRC Parser

private enum LRCParser {
    static func parse(_ lrc: String) -> [LyricLine] {
        let pattern = #"\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var entries: [(time: Double, text: String)] = []

        for rawLine in lrc.components(separatedBy: .newlines) {
            let ns = rawLine as NSString
            let matches = regex.matches(in: rawLine, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let lastMatchEnd = matches.last!.range.location + matches.last!.range.length
            let text = ns.substring(from: lastMatchEnd).trimmingCharacters(in: .whitespacesAndNewlines)

            for m in matches {
                let min = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Double(ns.substring(with: m.range(at: 2))) ?? 0
                var frac = 0.0
                if m.range(at: 3).location != NSNotFound {
                    let fStr = ns.substring(with: m.range(at: 3))
                    if fStr.count == 2 { frac = (Double(fStr) ?? 0) / 100.0 }
                    else if fStr.count == 3 { frac = (Double(fStr) ?? 0) / 1000.0 }
                    else { frac = (Double(fStr) ?? 0) / 10.0 }
                }
                entries.append((min * 60.0 + sec + frac, text))
            }
        }

        let sorted = entries.sorted { $0.time < $1.time }
        var lines: [LyricLine] = []
        for (idx, item) in sorted.enumerated() {
            guard !item.text.isEmpty else { continue }
            let nextTime = (idx + 1 < sorted.count) ? sorted[idx + 1].time : (item.time + 4.0)
            lines.append(LyricLine(index: idx, startTime: item.time, endTime: nextTime, text: item.text))
        }
        return lines
    }
}
