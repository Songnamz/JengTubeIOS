import Foundation
import UserNotifications

/// Seconds really played per day and per channel, for the last 90 days, with an optional daily limit.
@MainActor
final class WatchTime: ObservableObject {
    static let shared = WatchTime()

    /// Same short keys as the Android app's backup.
    struct Day: Codable, Equatable {
        var s: Int = 0
        var c: [String: Int] = [:]
    }

    /// Not published every second: screens see it change each time it's saved (every 30 seconds).
    private(set) var days: [String: Day]
    @Published var limitMinutes: Int {
        didSet { UserDefaults.standard.set(limitMinutes, forKey: "watch_limit") }
    }
    private var unsaved = 0

    private init() {
        days = Storage.load([String: Day].self, "watch_time") ?? [:]
        limitMinutes = UserDefaults.standard.integer(forKey: "watch_limit")
    }

    var today: Int { days[Format.dayKey(Date())]?.s ?? 0 }

    /// Called about once a second while a video plays. Returns a message the moment the limit is passed.
    func add(seconds: Int, channel: String) -> String? {
        let key = Format.dayKey(Date())
        var day = days[key] ?? Day()
        let before = day.s
        day.s += seconds
        day.c[channel.isEmpty ? "?" : channel, default: 0] += seconds
        days[key] = day
        unsaved += seconds
        if unsaved >= 30 { save() }
        let limit = limitMinutes * 60
        guard limit > 0, before < limit, day.s >= limit else { return nil }
        let text = tr("You've watched %@ today, your daily limit.", Format.watchTime(limit))
        let content = UNMutableNotificationContent()
        content.title = tr("Time for a break?")
        content.body = text
        let request = UNNotificationRequest(identifier: "watch_limit", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        return text
    }

    /// Oldest first, today last.
    func lastDays(_ count: Int) -> [(date: Date, day: Day)] {
        let calendar = Calendar(identifier: .gregorian)
        return (0..<count).reversed().compactMap { back -> (date: Date, day: Day)? in
            guard let date = calendar.date(byAdding: .day, value: -back, to: Date()) else { return nil }
            return (date: date, day: days[Format.dayKey(date)] ?? Day())
        }
    }

    func topChannels(_ count: Int) -> [(name: String, seconds: Int)] {
        var totals: [String: Int] = [:]
        for entry in lastDays(count) { totals.merge(entry.day.c, uniquingKeysWith: +) }
        return totals.sorted { $0.value > $1.value }.map { (name: $0.key, seconds: $0.value) }
    }

    func clear() {
        days = [:]
        save()
    }

    /// For a day in both, the larger count is kept.
    func merge(_ incoming: [String: Day]) {
        days.merge(incoming) { $0.s >= $1.s ? $0 : $1 }
        save()
    }

    func save() {
        objectWillChange.send()
        unsaved = 0
        if let cutoff = Calendar(identifier: .gregorian).date(byAdding: .day, value: -90, to: Date()) {
            let key = Format.dayKey(cutoff)
            for old in days.keys.filter({ $0 < key }) { days[old] = nil }
        }
        Storage.save(days, "watch_time")
    }
}
