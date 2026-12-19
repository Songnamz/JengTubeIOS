import Foundation

/// One small JSON file per kind of data, in Application Support.
enum Storage {
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    /// Saving happens here, in order, so the screens never wait for the disk.
    private static let writer = DispatchQueue(label: "xyz.jeng.jengtube.storage", qos: .utility)

    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        // A save still on its way is written first.
        writer.sync {}
        let url = directory.appendingPathComponent(name + ".json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let value = try? JSONDecoder().decode(type, from: data) { return value }
        // Keep the unreadable file instead of silently replacing it with an empty one.
        let broken = directory.appendingPathComponent(name + ".broken.json")
        try? FileManager.default.removeItem(at: broken)
        try? FileManager.default.copyItem(at: url, to: broken)
        return nil
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        let url = directory.appendingPathComponent(name + ".json")
        writer.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Waits until everything asked for is on disk (before the app is suspended).
    static func flush() { writer.sync {} }
}

// MARK: - Settings

struct AppSettings: Codable, Equatable {
    /// Best height to play, e.g. 720.
    var quality = 720
    var backgroundPlay = true
    var autoPip = true
    var autoplay = true
    var sponsorBlock = true
    var sponsorSkip: Set<String> = SponsorBlock.defaultSkip
    /// Height to download, or 0 for audio only.
    var downloadQuality = 720
    /// Caption languages ("" = off).
    var subtitle1 = ""
    var subtitle2 = ""

    static let qualities = [144, 240, 360, 480, 720, 1080, 1440, 2160]
}

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    @Published var value: AppSettings {
        didSet { if value != oldValue { Storage.save(value, "settings") } }
    }

    private init() { value = Storage.load(AppSettings.self, "settings") ?? AppSettings() }
}

// MARK: - History and searches

/// Watch history (with resume positions), searches, and videos that only play in the web player.
@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    /// Newest first.
    @Published private(set) var history: [WatchEntry] { didSet { reindex() } }
    /// Video id -> place in `history`, so every thumbnail finds its progress at once.
    private var places: [String: Int] = [:]
    @Published private(set) var searches: [SearchEntry]
    /// Video id -> when it was added.
    @Published private(set) var webVideos: [String: Date]

    private init() {
        history = Storage.load([WatchEntry].self, "history") ?? []
        searches = Storage.load([SearchEntry].self, "searches") ?? []
        webVideos = Storage.load([String: Date].self, "web_videos") ?? [:]
        reindex()
    }

    private func reindex() {
        var map = [String: Int](minimumCapacity: history.count)
        for (i, e) in history.enumerated() where map[e.id] == nil { map[e.id] = i }
        places = map
    }

    var unfinished: [WatchEntry] {
        Array(history.lazy.filter { e in
            guard let f = e.fraction else { return false }
            return e.position > 10 && f < 0.95
        }.prefix(15))
    }

    func entry(_ id: String) -> WatchEntry? {
        guard let i = places[id], i < history.count else { return nil }
        return history[i]
    }

    func record(_ video: VideoItem, position: Double) {
        history.removeAll { $0.id == video.id }
        history.insert(WatchEntry(video: video, position: position, watchedAt: Date()), at: 0)
        if history.count > 3000 { history.removeLast(history.count - 3000) }
        saveHistory()
    }

    func removeHistory(_ id: String) {
        history.removeAll { $0.id == id }
        saveHistory()
    }

    func clearHistory() {
        history = []
        saveHistory()
    }

    func addSearch(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searches.removeAll { $0.query.caseInsensitiveCompare(q) == .orderedSame }
        searches.insert(SearchEntry(query: q, searchedAt: Date()), at: 0)
        if searches.count > 200 { searches.removeLast(searches.count - 200) }
        Storage.save(searches, "searches")
    }

    func removeSearch(_ query: String) {
        searches.removeAll { $0.query == query }
        Storage.save(searches, "searches")
    }

    func clearSearches() {
        searches = []
        Storage.save(searches, "searches")
    }

    /// Remembered for a week: by then the normal player may work again.
    func needsWebPlayer(_ id: String) -> Bool {
        guard let added = webVideos[id] else { return false }
        return Date().timeIntervalSince(added) < 7 * 86_400
    }

    func rememberWebPlayer(_ id: String) {
        webVideos[id] = Date()
        Storage.save(webVideos, "web_videos")
    }

    func forgetWebPlayer(_ id: String) {
        webVideos[id] = nil
        Storage.save(webVideos, "web_videos")
    }

    /// Adds a backup's entries; for a video in both, the more recent one wins. Returns how many were new.
    func merge(history incoming: [WatchEntry], searches newSearches: [SearchEntry], web: [String: Date]) -> (videos: Int, searches: Int) {
        let before = Set(history.map(\.id))
        let merged = Dictionary((history + incoming).map { ($0.id, $0) }, uniquingKeysWith: { a, b in b.watchedAt > a.watchedAt ? b : a })
        history = merged.values.sorted { $0.watchedAt > $1.watchedAt }

        let searchesBefore = Set(searches.map(\.query))
        let mergedSearches = Dictionary((searches + newSearches).map { ($0.query, $0) }, uniquingKeysWith: { a, b in b.searchedAt > a.searchedAt ? b : a })
        searches = mergedSearches.values.sorted { $0.searchedAt > $1.searchedAt }

        webVideos.merge(web) { max($0, $1) }
        saveHistory()
        Storage.save(searches, "searches")
        Storage.save(webVideos, "web_videos")
        return (merged.count - before.count, mergedSearches.count - searchesBefore.count)
    }

    private func saveHistory() { Storage.save(history, "history") }
}

// MARK: - Channels

/// Channels you follow on this phone, your own channel groups, and the signed-in account's subscriptions.
@MainActor
final class Channels: ObservableObject {
    static let shared = Channels()
    @Published private(set) var followed: [ChannelRef]
    @Published private(set) var groups: [ChannelGroup]
    /// A copy of what YouTube has; `GoogleAccount` keeps it up to date.
    @Published private(set) var subscriptions: [Subscription]

    private init() {
        subscriptions = Storage.load([Subscription].self, "subscriptions") ?? []
        followed = Storage.load([ChannelRef].self, "followed") ?? []
        groups = Storage.load([ChannelGroup].self, "groups") ?? []
    }

    /// Subscribed to or followed, once.
    var following: [ChannelRef] { Self.once(subscriptions.map(\.channel) + followed) }

    /// Those and every channel in a group, once.
    var all: [ChannelRef] { Self.once(following + groups.flatMap(\.channels)) }

    private static func once(_ channels: [ChannelRef]) -> [ChannelRef] {
        var seen = Set<String>()
        return channels.filter { seen.insert($0.id).inserted }
    }

    func isFollowed(_ id: String) -> Bool { subscription(id) != nil || followed.contains { $0.id == id } }

    func subscription(_ channelId: String) -> Subscription? { subscriptions.first { $0.channel.id == channelId } }

    func setSubscriptions(_ list: [Subscription]) {
        guard list != subscriptions else { return }
        subscriptions = list
        Storage.save(subscriptions, "subscriptions")
    }

    func addSubscription(_ new: Subscription) {
        setSubscriptions([new] + subscriptions.filter { $0.channel.id != new.channel.id })
    }

    func removeSubscription(_ channelId: String) {
        setSubscriptions(subscriptions.filter { $0.channel.id != channelId })
    }

    func setFollowed(_ channel: ChannelRef, _ on: Bool) {
        followed.removeAll { $0.id == channel.id }
        if on { followed.append(channel) }
        save()
    }

    /// Returns how many were new.
    @discardableResult
    func follow(_ channels: [ChannelRef]) -> Int {
        let new = channels.filter { c in !followed.contains { $0.id == c.id } }
        followed += new
        save()
        return new.count
    }

    func createGroup(_ name: String, first: ChannelRef? = nil) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        groups.append(ChannelGroup(id: UUID().uuidString, name: n, channels: first.map { [$0] } ?? []))
        save()
    }

    func renameGroup(_ id: String, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[i].name = n
        save()
    }

    func deleteGroup(_ id: String) {
        groups.removeAll { $0.id == id }
        save()
    }

    func setMember(_ groupId: String, _ channel: ChannelRef, _ member: Bool) {
        guard let i = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups[i].channels.removeAll { $0.id == channel.id }
        if member { groups[i].channels.append(channel) }
        save()
    }

    /// Adds a backup's groups: same-named groups are merged.
    func merge(_ incoming: [ChannelGroup]) {
        for g in incoming where !g.name.isEmpty {
            if let i = groups.firstIndex(where: { $0.name.caseInsensitiveCompare(g.name) == .orderedSame }) {
                let mine = Set(groups[i].channels.map(\.id))
                groups[i].channels += g.channels.filter { !mine.contains($0.id) }
            } else {
                var copy = g
                if groups.contains(where: { $0.id == g.id }) { copy.id = UUID().uuidString }
                groups.append(copy)
            }
        }
        save()
    }

    private func save() {
        Storage.save(followed, "followed")
        Storage.save(groups, "groups")
    }

    /// Google Takeout's subscriptions.csv: channel id, address, title. The header row is translated,
    /// so rows are recognised by the id itself.
    nonisolated static func parseTakeout(_ csv: String) -> [ChannelRef] {
        csv.split(whereSeparator: \.isNewline).compactMap { line -> ChannelRef? in
            let parts = line.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { return nil }
            let id = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "\" \u{FEFF}"))
            guard id.hasPrefix("UC"), id.count == 24 else { return nil }
            var title = parts[2].trimmingCharacters(in: .whitespaces)
            if title.count >= 2, title.hasPrefix("\""), title.hasSuffix("\"") {
                title = String(title.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
            }
            return ChannelRef(id: id, name: title, avatar: nil)
        }
    }
}

// MARK: - Error log

/// The last failures, for Settings > Error log. Stays on the phone.
@MainActor
final class ErrorLog: ObservableObject {
    static let shared = ErrorLog()

    struct Entry: Codable, Identifiable, Hashable {
        var id = UUID()
        var date = Date()
        var what: String
        var detail: String
    }

    @Published private(set) var entries: [Entry]

    private init() { entries = Storage.load([Entry].self, "errors") ?? [] }

    func add(_ what: String, _ error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        add(what, detail: "\(error.localizedDescription)\n\(String(reflecting: error))")
    }

    func add(_ what: String, detail: String) {
        entries.insert(Entry(what: what, detail: String(detail.prefix(4000))), at: 0)
        if entries.count > 100 { entries.removeLast(entries.count - 100) }
        Storage.save(entries, "errors")
    }

    func clear() {
        entries = []
        Storage.save(entries, "errors")
    }
}
