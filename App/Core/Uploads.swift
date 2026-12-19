import BackgroundTasks
import Foundation
import UserNotifications

/// New videos from the channels you follow, from YouTube's public RSS feeds. Checked when you open
/// the app and, with notifications on, whenever iOS lets the app run in the background (it decides
/// when; a few times a day for an app you use daily).
@MainActor
final class Uploads: ObservableObject {
    static let shared = Uploads()
    nonisolated static let taskId = "xyz.jeng.jengtube.uploads"

    struct Entry: Codable, Identifiable, Hashable {
        var video: VideoItem
        var publishedAt: Date
        var read: Bool
        var id: String { video.id }
    }

    private struct Saved: Codable {
        var entries: [Entry] = []
        /// Channels checked before. The first check of a channel only records what's there.
        var known: Set<String> = []
        var lastCheck = Date.distantPast
        var notify = false
    }

    @Published private var saved: Saved
    @Published private(set) var checking = false

    private init() { saved = Storage.load(Saved.self, "uploads") ?? Saved() }

    var entries: [Entry] { saved.entries }
    var unread: Int { saved.entries.filter { !$0.read }.count }
    var notify: Bool { saved.notify }

    func markAllRead() {
        guard unread > 0 else { return }
        for i in saved.entries.indices { saved.entries[i].read = true }
        save()
    }

    /// After changing accounts: drops videos of channels you no longer follow.
    func forgetOthers() {
        let mine = Set(Channels.shared.following.map(\.id))
        let kept = saved.entries.filter { mine.contains($0.video.channelId ?? "") }
        guard kept.count != saved.entries.count else { return }
        saved.entries = kept
        save()
    }

    /// Returns false when notifications aren't allowed in iOS Settings.
    func setNotify(_ on: Bool) async -> Bool {
        var allowed = true
        if on { allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false }
        saved.notify = on && allowed
        save()
        if saved.notify { schedule() } else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskId) }
        return allowed
    }

    /// When the app comes to the front: not more than every 30 minutes.
    func checkIfDue() async {
        guard Date().timeIntervalSince(saved.lastCheck) > 30 * 60 else { return }
        _ = try? await check()
    }

    /// Returns the new ones.
    @discardableResult
    func check() async throws -> [Entry] {
        let channels = Channels.shared.following
        guard !checking, !channels.isEmpty else { return [] }
        checking = true
        defer { checking = false }
        let videos = try await ChannelFeed.merged(channels)
        let fresh = Self.fresh(videos, have: Set(saved.entries.map(\.id)), known: saved.known, now: Date())
        // Only channels that answered: the others are looked at properly next time.
        saved.known = saved.known.intersection(channels.map(\.id)).union(videos.compactMap(\.channelId))
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        saved.entries = (fresh + saved.entries).filter { $0.publishedAt > cutoff }.sorted { $0.publishedAt > $1.publishedAt }
        saved.lastCheck = Date()
        save()
        return fresh.filter { !$0.read }
    }

    /// Videos of the last three days not seen before. Those of a channel checked for the first time
    /// count as read, so following one doesn't flood you with its old videos.
    nonisolated static func fresh(_ videos: [VideoItem], have: Set<String>, known: Set<String>, now: Date) -> [Entry] {
        var seen = have
        return videos.compactMap { v -> Entry? in
            guard let date = v.publishedAt, now.timeIntervalSince(date) < 3 * 86_400, seen.insert(v.id).inserted else { return nil }
            return Entry(video: v, publishedAt: date, read: !known.contains(v.channelId ?? ""))
        }
    }

    private func save() { Storage.save(saved, "uploads") }

    // MARK: In the background

    /// Call before the app has finished launching.
    nonisolated static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskId, using: .main) { task in
            MainActor.assumeIsolated { shared.run(task) }
        }
    }

    func schedule() {
        guard saved.notify else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskId)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 2 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    private func run(_ task: BGTask) {
        schedule()
        let work = Task {
            let found = try? await check()
            if let found { await post(found) }
            task.setTaskCompleted(success: found != nil)
        }
        task.expirationHandler = { work.cancel() }
    }

    private func post(_ new: [Entry]) async {
        let visible = new.filter { FeedFilter.shared.hidden.visible($0.video) }
        for entry in visible.prefix(10) {
            let content = UNMutableNotificationContent()
            content.title = entry.video.channelName
            content.body = entry.video.title
            content.threadIdentifier = "uploads"
            content.userInfo = ["videoId": entry.id]
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "upload-" + entry.id, content: content, trigger: nil))
        }
    }
}
