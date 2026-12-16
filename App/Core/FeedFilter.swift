import Foundation
import Observation

/// What you don't want to see. "Not interested" videos and "Don't recommend" channels stay out of
/// Home and Up next; blocked channels and hidden words disappear everywhere.
struct Hidden: Codable, Equatable {
    struct Video: Codable, Hashable, Identifiable {
        var id: String
        var title: String
        var channel: String
        var thumb: String?
    }

    /// A channel by its id when known (names can repeat), else by its name.
    struct Channel: Codable, Hashable, Identifiable {
        var channelId: String?
        var name: String
        var avatar: String?

        var id: String {
            if let channelId { return "id:" + channelId }
            return "name:" + name.trimmingCharacters(in: .whitespaces).lowercased()
        }

        func matches(_ otherId: String?, _ otherName: String) -> Bool {
            if let channelId, let otherId { return channelId == otherId }
            let mine = name.trimmingCharacters(in: .whitespaces)
            return !mine.isEmpty && mine.caseInsensitiveCompare(otherName.trimmingCharacters(in: .whitespaces)) == .orderedSame
        }
    }

    var videos: [Video] = []
    var notRecommended: [Channel] = []
    var blocked: [Channel] = []
    var keywords: [String] = []

    func isBlocked(_ channelId: String?, _ name: String) -> Bool {
        blocked.contains { $0.matches(channelId, name) }
    }

    /// Shown anywhere: its channel isn't blocked and its title has none of your hidden words.
    func visible(_ v: VideoItem) -> Bool {
        if isBlocked(v.channelId, v.channelName) { return false }
        let title = v.title.lowercased()
        return !keywords.contains { title.contains($0.lowercased()) }
    }

    /// Shown as a recommendation (Home, Up next, autoplay).
    func allows(_ v: VideoItem) -> Bool {
        visible(v)
            && !videos.contains { $0.id == v.id }
            && !notRecommended.contains { $0.matches(v.channelId, v.channelName) }
    }
}

@MainActor @Observable
final class FeedFilter {
    static let shared = FeedFilter()
    private(set) var hidden: Hidden

    private init() { hidden = Storage.load(Hidden.self, "hidden") ?? Hidden() }

    func hideVideo(_ v: VideoItem) {
        update { h in
            h.videos.removeAll { $0.id == v.id }
            h.videos.append(Hidden.Video(id: v.id, title: v.title, channel: v.channelName, thumb: v.thumbnailURL))
        }
    }

    func dontRecommend(_ v: VideoItem) {
        let c = Hidden.Channel(channelId: v.channelId, name: v.channelName, avatar: v.channelAvatar)
        update { h in
            h.notRecommended.removeAll { $0.id == c.id }
            h.notRecommended.append(c)
        }
    }

    func block(id: String?, name: String, avatar: String?) {
        let c = Hidden.Channel(channelId: id, name: name, avatar: avatar)
        update { h in
            h.blocked.removeAll { $0.id == c.id }
            h.blocked.append(c)
        }
    }

    func unblock(id: String?, name: String) {
        update { h in h.blocked.removeAll { $0.matches(id, name) } }
    }

    func addKeyword(_ word: String) {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !hidden.keywords.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) else { return }
        update { h in h.keywords.append(w) }
    }

    func update(_ change: (inout Hidden) -> Void) {
        var h = hidden
        change(&h)
        hidden = h
        Storage.save(h, "hidden")
    }

    /// Adds what a backup hid or blocked. Returns how many entries were new.
    func merge(_ other: Hidden) -> Int {
        let now = hidden
        let videos = other.videos.filter { v in !now.videos.contains { $0.id == v.id } }
        let quiet = other.notRecommended.filter { c in !now.notRecommended.contains { $0.id == c.id } }
        let blocked = other.blocked.filter { c in !now.blocked.contains { $0.id == c.id } }
        let words = other.keywords.filter { w in !now.keywords.contains { $0.caseInsensitiveCompare(w) == .orderedSame } }
        update { h in
            h.videos += videos
            h.notRecommended += quiet
            h.blocked += blocked
            h.keywords += words
        }
        return videos.count + quiet.count + blocked.count + words.count
    }
}
