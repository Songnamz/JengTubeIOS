import Foundation

struct CaptionLine: Hashable, Identifiable {
    var start: Double
    var end: Double
    var text: String
    var id: Double { start }
}

/// A video's captions as timed lines: for both subtitle lines and for searching inside a video.
enum Captions {
    struct RateLimited: LocalizedError {
        var errorDescription: String? { tr("YouTube is limiting caption requests right now. Try again in a few minutes.") }
    }

    /// The track to use for a language: the video's own captions, then automatic ones, then translated.
    static func track(_ language: String, in tracks: [CaptionTrack]) -> CaptionTrack? {
        guard !language.isEmpty else { return nil }
        func rank(_ t: CaptionTrack) -> Int { t.translated ? 2 : (t.automatic ? 1 : 0) }
        return tracks.filter { $0.language == language || $0.language.hasPrefix(language + "-") }.min { rank($0) < rank($1) }
    }

    @MainActor private static var cache: [URL: [CaptionLine]] = [:]
    /// After YouTube says "too many requests", no caption requests until then: asking again only makes it stricter.
    @MainActor private static var coolDownUntil = Date.distantPast

    @MainActor
    static func load(_ track: CaptionTrack) async throws -> [CaptionLine] {
        guard var comps = URLComponents(url: track.url, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        comps.queryItems = (comps.queryItems ?? []).filter { $0.name != "fmt" } + [URLQueryItem(name: "fmt", value: "json3")]
        guard let url = comps.url else { throw URLError(.badURL) }
        if let lines = cache[url] { return lines }
        if Date() < coolDownUntil { throw RateLimited() }
        // One more try after a pause, then leave YouTube alone for ten minutes.
        for attempt in 0..<2 {
            var request = URLRequest(url: url)
            request.setValue("com.google.ios.youtube/21.13.6 (iPhone16,2; U; CPU iOS 26_4 like Mac OS X;)", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200:
                let lines = try parse(data)
                if !lines.isEmpty {
                    if cache.count > 8 { cache.removeAll() }
                    cache[url] = lines
                }
                return lines
            case 429:
                if attempt == 0 { try await Task.sleep(seconds: 2.5) }
            default:
                throw URLError(.badServerResponse)
            }
        }
        coolDownUntil = Date().addingTimeInterval(600)
        throw RateLimited()
    }

    static func parse(_ data: Data) throws -> [CaptionLine] {
        struct Document: Decodable {
            struct Event: Decodable {
                struct Segment: Decodable { let utf8: String? }
                let tStartMs: Double?
                let dDurationMs: Double?
                let segs: [Segment]?
            }
            let events: [Event]?
        }
        if data.isEmpty { return [] }
        let events = try JSONDecoder().decode(Document.self, from: data).events ?? []
        var lines = events.compactMap { e -> CaptionLine? in
            let text = clean((e.segs ?? []).compactMap(\.utf8).joined())
            guard let start = e.tStartMs, !text.isEmpty else { return nil }
            return CaptionLine(start: start / 1000, end: (start + max(500, e.dDurationMs ?? 0)) / 1000, text: text)
        }
        // Automatic captions overlap: each line ends when the next one starts.
        for i in lines.indices.dropLast() where lines[i].end > lines[i + 1].start && lines[i + 1].start > lines[i].start {
            lines[i].end = lines[i + 1].start
        }
        return lines
    }

    /// Without sound labels such as [เพลง], [Music] or [ปรบมือ]: only what's said or sung.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\\[[^\\]]*\\]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The line at `time`, or nil. Lines are in time order.
    static func line(at time: Double, in lines: [CaptionLine]) -> CaptionLine? {
        var lo = 0, hi = lines.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].start <= time { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found >= 0 && time < lines[found].end ? lines[found] : nil
    }
}
