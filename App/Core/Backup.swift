import Foundation

/// The same JSON file as the Android app, so a backup moves between the two in either direction.
enum Backup {
    struct NotABackup: LocalizedError {
        var errorDescription: String? { tr("This file isn't a JengTube backup") }
    }

    /// What a backup file holds, read without touching the app's data.
    struct Contents {
        var history: [WatchEntry] = []
        var searches: [SearchEntry] = []
        var web: [String: Date] = [:]
        var hidden = Hidden()
        var groups: [ChannelGroup] = []
        var followed: [ChannelRef] = []
        var watchTime: [String: WatchTime.Day] = [:]
        var settings: [String: Any] = [:]
    }

    static var fileName: String { "JengTube-backup-\(Format.dayKey(Date())).json" }

    // MARK: Reading

    private static func list(_ any: Any?) -> [[String: Any]] { any as? [[String: Any]] ?? [] }

    private static func str(_ o: [String: Any], _ k: String) -> String? {
        guard let s = o[k] as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func num(_ o: [String: Any], _ k: String) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
    private static func date(_ o: [String: Any], _ k: String) -> Date { Date(timeIntervalSince1970: num(o, k) / 1000) }

    private static func refs(_ any: Any?) -> [ChannelRef] {
        list(any).compactMap { o -> ChannelRef? in
            guard let id = str(o, "id") else { return nil }
            return ChannelRef(id: id, name: str(o, "name") ?? "", avatar: str(o, "avatar"))
        }
    }

    private static func hiddenChannels(_ any: Any?) -> [Hidden.Channel] {
        list(any).map { Hidden.Channel(channelId: str($0, "id"), name: str($0, "name") ?? "", avatar: str($0, "avatar")) }
    }

    static func parse(_ data: Data) throws -> Contents {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], root["app"] as? String == "JengTube" else {
            throw NotABackup()
        }
        var c = Contents()
        c.history = list(root["watchHistory"]).compactMap { o -> WatchEntry? in
            guard let id = str(o, "videoId") else { return nil }
            var video = VideoItem(id: id, title: str(o, "title") ?? "")
            video.thumbnailURL = str(o, "thumbnailUrl")
            video.channelName = str(o, "channelName") ?? ""
            video.channelId = str(o, "channelId")
            video.durationSeconds = max(0, Int(num(o, "durationSeconds")))
            return WatchEntry(video: video, position: num(o, "positionMs") / 1000, watchedAt: date(o, "watchedAt"))
        }
        c.searches = list(root["searchHistory"]).compactMap { o -> SearchEntry? in
            guard let query = str(o, "query") else { return nil }
            return SearchEntry(query: query, searchedAt: date(o, "searchedAt"))
        }
        for o in list(root["webPlayerVideos"]) {
            if let id = str(o, "videoId") { c.web[id] = date(o, "addedAt") }
        }
        if let h = root["hidden"] as? [String: Any] {
            c.hidden.videos = list(h["videos"]).compactMap { o -> Hidden.Video? in
                guard let id = str(o, "id") else { return nil }
                return Hidden.Video(id: id, title: str(o, "title") ?? "", channel: str(o, "channel") ?? "", thumb: str(o, "thumb"))
            }
            c.hidden.notRecommended = hiddenChannels(h["notRecommended"])
            c.hidden.blocked = hiddenChannels(h["blocked"])
            c.hidden.keywords = (h["keywords"] as? [String] ?? []).filter { !$0.isEmpty }
        }
        c.groups = list(root["channelGroups"]).map { o in
            ChannelGroup(id: str(o, "id") ?? UUID().uuidString, name: str(o, "name") ?? "", channels: refs(o["channels"]))
        }
        c.followed = refs(root["followed"])
        for (day, any) in root["watchTime"] as? [String: Any] ?? [:] {
            guard let o = any as? [String: Any] else { continue }
            let channels = (o["c"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
            c.watchTime[day] = WatchTime.Day(s: Int(num(o, "s")), c: channels)
        }
        c.settings = root["settings"] as? [String: Any] ?? [:]
        return c
    }

    /// Adds to what's here; never deletes anything. Returns a summary to show.
    @MainActor
    static func restore(_ data: Data) throws -> String {
        let c = try parse(data)
        let added = Library.shared.merge(history: c.history, searches: c.searches, web: c.web)
        let hidden = FeedFilter.shared.merge(c.hidden)
        Channels.shared.merge(c.groups)
        Channels.shared.follow(c.followed)
        WatchTime.shared.merge(c.watchTime)
        applySettings(c.settings)
        return tr("Restored %@ videos, %@ searches and %@ hidden items.", String(added.videos), String(added.searches), String(hidden))
    }

    @MainActor
    private static func applySettings(_ o: [String: Any]) {
        func height(_ key: String) -> Int? {
            guard let v = o[key] as? String else { return nil }
            return v == "audio" ? 0 : Int(v.replacingOccurrences(of: "p", with: ""))
        }
        var s = SettingsStore.shared.value
        if let q = height("defaultQuality"), q > 0 { s.quality = q }
        if let q = height("downloadQuality") { s.downloadQuality = q }
        if let v = o["backgroundPlay"] as? Bool { s.backgroundPlay = v }
        if let v = o["autoPip"] as? Bool { s.autoPip = v }
        if let v = o["autoplay"] as? Bool { s.autoplay = v }
        if let v = o["sponsorBlock"] as? Bool { s.sponsorBlock = v }
        if let v = o["sponsorSkip"] as? [String] { s.sponsorSkip = Set(v) }
        SettingsStore.shared.value = s
        if let limit = o["watchLimitMinutes"] as? Int { WatchTime.shared.limitMinutes = limit }
        if let lang = o["language"] as? String, ["system", "en", "th"].contains(lang), lang != I18n.shared.choice {
            I18n.shared.set(lang)
        }
    }

    // MARK: Writing

    private static func clean(_ o: [String: Any?]) -> [String: Any] { o.compactMapValues { $0 } }
    private static func ms(_ d: Date) -> Int { Int(d.timeIntervalSince1970 * 1000) }

    private static func json(_ c: ChannelRef) -> [String: Any] { clean(["id": c.id, "name": c.name, "avatar": c.avatar]) }
    private static func json(_ c: Hidden.Channel) -> [String: Any] { clean(["id": c.channelId, "name": c.name, "avatar": c.avatar]) }
    private static func json(_ v: Hidden.Video) -> [String: Any] {
        clean(["id": v.id, "title": v.title, "channel": v.channel, "thumb": v.thumb])
    }

    private static func json(_ e: WatchEntry) -> [String: Any] {
        var o: [String: Any] = [:]
        o["videoId"] = e.id
        o["url"] = e.video.url
        o["title"] = e.video.title
        o["channelName"] = e.video.channelName
        o["channelId"] = e.video.channelId
        o["thumbnailUrl"] = e.video.thumbnailURL
        o["durationSeconds"] = e.video.durationSeconds
        o["positionMs"] = Int(e.position * 1000)
        o["watchedAt"] = ms(e.watchedAt)
        return o
    }

    @MainActor
    static func export() throws -> Data {
        let s = SettingsStore.shared.value
        let h = FeedFilter.shared.hidden

        var settings: [String: Any] = [:]
        settings["language"] = I18n.shared.choice
        settings["defaultQuality"] = "\(s.quality)p"
        settings["backgroundPlay"] = s.backgroundPlay
        settings["autoPip"] = s.autoPip
        settings["autoplay"] = s.autoplay
        settings["sponsorBlock"] = s.sponsorBlock
        settings["sponsorSkip"] = s.sponsorSkip.sorted()
        settings["downloadQuality"] = s.downloadQuality == 0 ? "audio" : "\(s.downloadQuality)p"
        settings["watchLimitMinutes"] = WatchTime.shared.limitMinutes

        var hidden: [String: Any] = [:]
        hidden["videos"] = h.videos.map { json($0) }
        hidden["notRecommended"] = h.notRecommended.map { json($0) }
        hidden["blocked"] = h.blocked.map { json($0) }
        hidden["keywords"] = h.keywords

        var root: [String: Any] = [:]
        root["app"] = "JengTube"
        root["format"] = 1
        root["exportedAt"] = ms(Date())
        root["settings"] = settings
        root["hidden"] = hidden
        root["watchHistory"] = Library.shared.history.map { json($0) }
        root["searchHistory"] = Library.shared.searches.map { e -> [String: Any] in ["query": e.query, "searchedAt": ms(e.searchedAt)] }
        root["webPlayerVideos"] = Library.shared.webVideos.map { id, added -> [String: Any] in ["videoId": id, "addedAt": ms(added)] }
        root["channelGroups"] = Channels.shared.groups.map { g -> [String: Any] in
            ["id": g.id, "name": g.name, "channels": g.channels.map { json($0) }]
        }
        root["followed"] = Channels.shared.followed.map { json($0) }
        root["watchTime"] = WatchTime.shared.days.mapValues { d -> [String: Any] in ["s": d.s, "c": d.c] }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted])
    }
}
