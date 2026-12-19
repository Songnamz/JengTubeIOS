import Foundation

/// Home. "For you" is built on the phone from what you watch; the other categories are searches.
enum Recommendations {
    struct Category: Identifiable, Hashable {
        var id: String
        var label: String
        var queryEN: String
        var queryTH: String
    }

    static let forYou = "for_you"
    static let thaiHits = "thai_hits"
    static let categories: [Category] = [
        .init(id: forYou, label: "For you", queryEN: "", queryTH: ""),
        .init(id: thaiHits, label: "Thai Hits", queryEN: "", queryTH: ""),
        .init(id: "music", label: "Music", queryEN: "new music videos", queryTH: "เพลงใหม่ล่าสุด"),
        .init(id: "gaming", label: "Gaming", queryEN: "gaming videos", queryTH: "แคสเกม"),
        .init(id: "news", label: "News", queryEN: "news today", queryTH: "ข่าววันนี้"),
        .init(id: "movies", label: "Movies", queryEN: "new movie trailers", queryTH: "ตัวอย่างหนังใหม่"),
        .init(id: "live", label: "Live", queryEN: "live now", queryTH: "ไลฟ์สด"),
        .init(id: "podcasts", label: "Podcasts", queryEN: "podcast full episode", queryTH: "พอดแคสต์"),
    ]

    static func load(_ category: Category) async throws -> [VideoItem] {
        if category.id == thaiHits { return try await loadThaiHits() }
        if category.id != forYou {
            let parameter = category.id == "live" ? SearchFilters.liveNow : nil
            return try await YouTubeService.search(I18n.shared.thai ? category.queryTH : category.queryEN, parameter: parameter).videos
        }
        let (seeds, watched, channels) = await MainActor.run {
            (Array(Library.shared.history.prefix(5).map(\.id)), Set(Library.shared.history.prefix(200).map(\.id)), Array(Channels.shared.all.shuffled().prefix(40)))
        }
        var lists: [[VideoItem]] = []
        var lastError: Error?
        await withTaskGroup(of: Result<[VideoItem], Error>.self) { group in
            for id in seeds {
                group.addTask {
                    do { return .success(try await YouTubeService.details(id).related) } catch { return .failure(error) }
                }
            }
            if !channels.isEmpty {
                group.addTask {
                    do {
                        let week = Date().addingTimeInterval(-7 * 86_400)
                        return .success(try await ChannelFeed.merged(channels).filter { ($0.publishedAt ?? .distantPast) > week })
                    } catch { return .failure(error) }
                }
            }
            for await result in group {
                switch result {
                case .success(let list): lists.append(list)
                case .failure(let error): lastError = error
                }
            }
        }
        let mixed = interleave(lists).filter { !watched.contains($0.id) }
        if !mixed.isEmpty { return mixed }
        // Nothing watched or followed yet.
        do {
            return try await YouTubeService.search(I18n.shared.thai ? "คลิปมาแรงวันนี้" : "popular videos this week").videos
        } catch {
            throw lastError ?? error
        }
    }

    // MARK: Thai Hits

    /// The searches behind "Thai Hits", as in the Android app: YouTube has no Thai music chart, so these
    /// are the most-viewed Thai songs of this month and of this year, pop and luk thung.
    private static let thaiHitsSearches: [(query: String, uploaded: SearchFilters.Uploaded)] = [
        ("เพลงไทย", .month),
        ("เพลงใหม่ MV", .month),
        ("เพลงลูกทุ่ง", .month),
        ("เพลงฮิต", .year),
        ("เพลงไทย MV", .year),
        ("เพลงลูกทุ่ง", .year),
    ]

    /// Song-length Thai videos, most views first: two of this month's for each of this year's, so new
    /// hits stay near the top. Medleys, live streams and Shorts are left out.
    static func loadThaiHits() async throws -> [VideoItem] {
        var pages = [[VideoItem]?](repeating: nil, count: thaiHitsSearches.count)
        var firstError: Error?
        await withTaskGroup(of: (Int, Result<[VideoItem], Error>).self) { group in
            for (i, s) in thaiHitsSearches.enumerated() {
                group.addTask {
                    let filters = SearchFilters(kind: .videos, uploaded: s.uploaded, sort: .views)
                    do { return (i, .success(try await YouTubeService.search(s.query, filters: filters).videos)) } catch { return (i, .failure(error)) }
                }
            }
            for await (i, result) in group {
                switch result {
                case .success(let list): pages[i] = list.filter(isThaiSong)
                case .failure(let error): if firstError == nil { firstError = error }
                }
            }
        }
        guard pages.contains(where: { $0 != nil }) else { throw firstError ?? URLError(.badServerResponse) }
        func byViews(_ lists: [[VideoItem]]) -> [VideoItem] {
            let all = YouTubeService.unique(lists.flatMap { $0 })
            // Stable: equal counts keep YouTube's order.
            return all.enumerated().sorted { a, b in
                let va = viewCount(a.element.viewsText), vb = viewCount(b.element.viewsText)
                return va != vb ? va > vb : a.offset < b.offset
            }.map(\.element)
        }
        let recent = byViews(thaiHitsSearches.indices.filter { thaiHitsSearches[$0].uploaded == .month }.compactMap { pages[$0] })
        let ids = Set(recent.map(\.id))
        let older = byViews(thaiHitsSearches.indices.filter { thaiHitsSearches[$0].uploaded == .year }.compactMap { pages[$0] }).filter { !ids.contains($0.id) }
        var mixed: [VideoItem] = []
        mixed.reserveCapacity(recent.count + older.count)
        var r = recent.makeIterator(), o = older.makeIterator()
        var more = true
        while more {
            more = false
            for _ in 0..<2 { if let v = r.next() { mixed.append(v); more = true } }
            if let v = o.next() { mixed.append(v); more = true }
        }
        return mixed
    }

    private static func isThaiSong(_ v: VideoItem) -> Bool {
        guard !v.isLive, (100...600).contains(v.durationSeconds) else { return false }
        return (v.title + v.channelName).unicodeScalars.contains { (0x0E00...0x0E7F).contains($0.value) }
    }

    /// Views in "1.2M views", "1,234,567 views" or "การดู 1.2 ล้าน ครั้ง". 0 when there's no number.
    static func viewCount(_ text: String?) -> Double {
        guard let text else { return 0 }
        let lower = text.lowercased()
        var number = ""
        var rest = Substring("")
        var started = false
        for (i, ch) in zip(lower.indices, lower) {
            if ch.isASCII, ch.isNumber || (started && ch == ".") {
                number.append(ch)
                started = true
            } else if started, ch == "," {
                continue
            } else if started {
                rest = lower[i...]
                break
            }
        }
        guard let value = Double(number) else { return 0 }
        let unit = rest.trimmingCharacters(in: .whitespaces)
        let scales: [(String, Double)] = [("พันล้าน", 1e9), ("ล้าน", 1e6), ("แสน", 1e5), ("หมื่น", 1e4), ("พัน", 1e3), ("b", 1e9), ("m", 1e6), ("k", 1e3)]
        for (word, scale) in scales where unit.hasPrefix(word) {
            // "1.2 m views" but not "12 views".
            if word.count == 1, unit.count > 1, let next = unit.dropFirst().first, next.isLetter { continue }
            return value * scale
        }
        return value
    }

    /// One from each list in turn, without repeats.
    static func interleave(_ lists: [[VideoItem]]) -> [VideoItem] {
        var out: [VideoItem] = []
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where i < list.count { out.append(list[i]) }
        }
        return YouTubeService.unique(out)
    }
}
