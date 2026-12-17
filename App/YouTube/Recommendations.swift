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
    static let categories: [Category] = [
        .init(id: forYou, label: "For you", queryEN: "", queryTH: ""),
        .init(id: "music", label: "Music", queryEN: "new music videos", queryTH: "เพลงใหม่ล่าสุด"),
        .init(id: "gaming", label: "Gaming", queryEN: "gaming videos", queryTH: "แคสเกม"),
        .init(id: "news", label: "News", queryEN: "news today", queryTH: "ข่าววันนี้"),
        .init(id: "movies", label: "Movies", queryEN: "new movie trailers", queryTH: "ตัวอย่างหนังใหม่"),
        .init(id: "live", label: "Live", queryEN: "live now", queryTH: "ไลฟ์สด"),
        .init(id: "podcasts", label: "Podcasts", queryEN: "podcast full episode", queryTH: "พอดแคสต์"),
    ]

    static func load(_ category: Category) async throws -> [VideoItem] {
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

    /// One from each list in turn, without repeats.
    static func interleave(_ lists: [[VideoItem]]) -> [VideoItem] {
        var out: [VideoItem] = []
        for i in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where i < list.count { out.append(list[i]) }
        }
        return YouTubeService.unique(out)
    }
}
