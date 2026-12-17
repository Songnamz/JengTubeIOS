import Foundation

struct VideoItem: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var thumbnailURL: String?
    var channelName: String = ""
    var channelId: String?
    var channelAvatar: String?
    var viewsText: String?
    var durationSeconds: Int = 0
    var uploadedText: String?
    var isLive: Bool = false
    var publishedAt: Date?

    var url: String { "https://www.youtube.com/watch?v=\(id)" }

    /// The picture from the list, or YouTube's standard address for it.
    var thumbnail: URL? {
        URL(string: thumbnailURL ?? "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
    }
}

/// A channel you follow, or one in a group. `id` is the "UC…" channel id.
struct ChannelRef: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var avatar: String?
}

struct ChannelGroup: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var channels: [ChannelRef]
}

struct WatchEntry: Codable, Hashable, Identifiable {
    var video: VideoItem
    var position: Double
    var watchedAt: Date
    var id: String { video.id }

    /// How far you got (0...1), or nil when unknown.
    var fraction: Double? {
        guard video.durationSeconds > 0, position > 0 else { return nil }
        return min(1, position / Double(video.durationSeconds))
    }
}

struct SearchEntry: Codable, Hashable {
    var query: String
    var searchedAt: Date
}

enum YouTubeLink {
    /// The video id in a YouTube link, or in jengtube://open?url=<link> (what the Shortcut in the
    /// README sends). nil for anything else.
    static func videoId(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed) else { return nil }
        if comps.scheme?.lowercased() == "jengtube" {
            guard let inner = query(comps, "url"), !inner.lowercased().hasPrefix("jengtube") else { return valid(query(comps, "v")) }
            return videoId(in: inner)
        }
        guard let host = comps.host?.lowercased() else { return nil }
        let path = comps.path.split(separator: "/").map(String.init)
        if host == "youtu.be" { return valid(path.first) }
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        if let id = valid(query(comps, "v")) { return id }
        if path.count >= 2, ["live", "embed", "shorts", "v"].contains(path[0]) { return valid(path[1]) }
        return nil
    }

    /// What a link opens.
    enum Target: Equatable {
        /// `playlist`: the playlist or mix the link plays the video in.
        case video(String, playlist: String?)
        case playlist(String)
        /// The address of a channel's page.
        case channel(String)
    }

    /// nil for links that are none of these (YouTube's home page, other sites).
    static func of(_ text: String) -> Target? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed) else { return nil }
        if comps.scheme?.lowercased() == "jengtube", let inner = query(comps, "url"), !inner.lowercased().hasPrefix("jengtube") { return of(inner) }
        let list = query(comps, "list").flatMap { $0.isEmpty ? nil : $0 }
        if let id = videoId(in: trimmed) { return .video(id, playlist: list) }
        guard let host = comps.host?.lowercased(), host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        // Encoded: channel names can be in Thai.
        let path = comps.percentEncodedPath.split(separator: "/").map(String.init)
        guard let first = path.first else { return nil }
        if first == "playlist" || first == "watch" { return list.map { .playlist($0) } }
        if first.hasPrefix("@"), first.count > 1 { return .channel("https://www.youtube.com/" + first) }
        if ["channel", "c", "user"].contains(first), path.count > 1 { return .channel("https://www.youtube.com/\(first)/\(path[1])") }
        return nil
    }

    private static func query(_ comps: URLComponents, _ name: String) -> String? {
        comps.queryItems?.first { $0.name == name }?.value
    }

    private static func valid(_ s: String?) -> String? {
        guard let s, s.count == 11 else { return nil }
        let ok = s.allSatisfy { c in c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "_") }
        return ok ? s : nil
    }
}

enum Format {
    /// "1:02:03" or "4:05".
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        let h = s / 3600, m = (s % 3600) / 60, r = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%d:%02d", m, r)
    }

    /// Seconds in "1:02:03", or 0 for anything else ("live", "SHORTS").
    static func seconds(_ clock: String?) -> Int {
        guard let clock else { return 0 }
        let parts = clock.split(separator: ":").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 2, !parts.contains(nil) else { return 0 }
        return parts.reduce(0) { $0 * 60 + ($1 ?? 0) }
    }

    static func watchTime(_ seconds: Int) -> String {
        let h = seconds / 3600, m = (seconds % 3600) / 60
        return h > 0 ? tr("%@ h %@ min", String(h), String(m)) : tr("%@ min", String(m))
    }

    static func ago(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: I18n.shared.thai ? "th" : "en")
        return f.localizedString(for: date, relativeTo: Date())
    }

    static func count(_ n: Int) -> String {
        n.formatted(.number.notation(.compactName).locale(Locale(identifier: I18n.shared.thai ? "th" : "en")))
    }

    /// "2026-12-16", the same keys as the Android app's watch time.
    static func dayKey(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
