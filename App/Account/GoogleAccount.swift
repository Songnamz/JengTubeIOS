import Foundation
import Observation

/// The Google accounts added to the app, the one in use, and what it has on YouTube.
@MainActor @Observable
final class GoogleAccount {
    static let shared = GoogleAccount()

    /// A YouTube channel: one Google account can have several.
    struct Account: Codable, Hashable, Identifiable {
        /// The channel's id, or "google-…" for an account without one.
        var id: String
        var name: String
        var handle: String?
        var avatar: String?
    }

    struct NotSignedIn: LocalizedError {
        var errorDescription: String? { tr("Sign in with Google first (Settings > Account).") }
    }

    private struct Saved: Codable {
        var accounts: [Account] = []
        var current: String?
        var syncedAt = Date.distantPast
    }

    private struct Live {
        var account: String
        var tokens: SignIn.Tokens
    }

    private struct Renewal {
        var account: String
        var task: Task<SignIn.Tokens, Error>
    }

    private var saved: Saved
    private(set) var working = false
    /// Shown as an alert.
    var problem: String?
    /// The current account's own playlists. nil until loaded.
    private(set) var playlists: [PlaylistRef]?
    @ObservationIgnored private var playlistsAt = Date.distantPast
    @ObservationIgnored private var refreshTokens: [String: String]?
    @ObservationIgnored private var live: Live?
    @ObservationIgnored private var renewal: Renewal?

    private init() { saved = Storage.load(Saved.self, "google") ?? Saved() }

    var accounts: [Account] { saved.accounts }
    var current: Account? { saved.accounts.first { $0.id == saved.current } }
    var isSignedIn: Bool { current != nil }

    // MARK: Signing in and out

    /// The first account, or another one.
    func signIn() async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let tokens = try await SignIn.run()
            guard let refresh = tokens.refresh else { throw SignIn.Problem.refused("no refresh token") }
            let channel = try await DataAPI.profile(token: tokens.access)
            let account = channel ?? Account(id: "google-" + UUID().uuidString, name: tr("Google account"))
            var all = secrets()
            all[account.id] = refresh
            let kept = keep(all)
            if let i = saved.accounts.firstIndex(where: { $0.id == account.id }) {
                saved.accounts[i] = account
            } else {
                saved.accounts.append(account)
            }
            live = Live(account: account.id, tokens: tokens)
            use(account.id)
            if !kept { problem = tr("iOS didn't let the app save your sign-in, so you'll be signed out when the app closes.") }
        } catch SignIn.Problem.cancelled {
            return
        } catch {
            report("Sign in", error)
        }
    }

    func switchTo(_ id: String) {
        guard id != saved.current, saved.accounts.contains(where: { $0.id == id }) else { return }
        use(id)
    }

    /// Leaves the current account; another added one takes over. This only forgets it here: telling
    /// Google to end the access would sign out the Android app too, as both are one Google project.
    func signOut() {
        guard let id = saved.current else { return }
        forget(id)
    }

    private func forget(_ id: String) {
        var all = secrets()
        all[id] = nil
        _ = keep(all)
        saved.accounts.removeAll { $0.id == id }
        if live?.account == id { live = nil }
        if saved.current == id { use(saved.accounts.first?.id) } else { save() }
    }

    private func use(_ id: String?) {
        if id != saved.current {
            playlists = nil
            Channels.shared.setSubscriptions([])
        }
        saved.current = id
        saved.syncedAt = .distantPast
        save()
        if id == nil {
            Uploads.shared.forgetOthers()
        } else {
            Task {
                await sync(olderThan: 0)
                await loadPlaylists(fresh: true)
            }
        }
    }

    private func save() { Storage.save(saved, "google") }

    private func secrets() -> [String: String] {
        if let refreshTokens { return refreshTokens }
        let found = Secrets.load()
        // Empty can also mean the phone hasn't been unlocked yet: look again next time.
        if !found.isEmpty { refreshTokens = found }
        return found
    }

    private func keep(_ tokens: [String: String]) -> Bool {
        refreshTokens = tokens
        return Secrets.save(tokens)
    }

    /// Logs an error and shows it.
    func report(_ what: String, _ error: Error) {
        ErrorLog.shared.add(what, error)
        problem = error.localizedDescription
    }

    // MARK: Access

    /// A token for the current account, renewed when it runs out. `instead`: one YouTube refused.
    func accessToken(instead refused: String? = nil) async throws -> String {
        guard let id = saved.current else { throw NotSignedIn() }
        if let live, live.account == id, live.tokens.expires.timeIntervalSinceNow > 60, live.tokens.access != refused {
            return live.tokens.access
        }
        if let renewal, renewal.account == id { return try await renewal.task.value.access }
        guard let refresh = secrets()[id] else { throw SignIn.Problem.expired }
        let task = Task { try await SignIn.renew(refresh) }
        renewal = Renewal(account: id, task: task)
        defer { if renewal?.account == id { renewal = nil } }
        do {
            let new = try await task.value
            if saved.accounts.contains(where: { $0.id == id }) { live = Live(account: id, tokens: new) }
            return new.access
        } catch SignIn.Problem.expired {
            forget(id)
            problem = SignIn.Problem.expired.localizedDescription
            throw SignIn.Problem.expired
        }
    }

    // MARK: What the account has

    /// Brings the subscriptions up to date, if they're older than `age` seconds.
    func sync(olderThan age: TimeInterval = 3600) async {
        guard let id = saved.current, Date().timeIntervalSince(saved.syncedAt) >= age else { return }
        do {
            let found = try await DataAPI.subscriptions()
            guard saved.current == id else { return }
            Channels.shared.setSubscriptions(found)
            saved.syncedAt = Date()
            save()
            Uploads.shared.forgetOthers()
        } catch {
            ErrorLog.shared.add("YouTube subscriptions", error)
        }
    }

    func loadPlaylists(fresh: Bool = false) async {
        guard let id = saved.current else { return }
        if !fresh, playlists != nil, Date().timeIntervalSince(playlistsAt) < 5 * 60 { return }
        do {
            let found = try await DataAPI.playlists()
            guard saved.current == id else { return }
            playlists = found
            playlistsAt = Date()
        } catch {
            ErrorLog.shared.add("YouTube playlists", error)
        }
    }

    func created(_ playlist: PlaylistRef) { playlists = [playlist] + (playlists ?? []) }

    /// The next look at the playlists asks YouTube for the new counts.
    func playlistsChanged() { playlistsAt = .distantPast }

    /// On: subscribes on YouTube, or follows on this phone when signed out. Off: ends both.
    func setFollowing(_ channel: ChannelRef, _ on: Bool) async {
        let channels = Channels.shared
        let id = saved.current
        do {
            if on, id != nil {
                if let new = try await DataAPI.subscribe(channel.id), saved.current == id { channels.addSubscription(new) }
            } else if on {
                channels.setFollowed(channel, true)
            } else {
                if let subscription = channels.subscription(channel.id) {
                    try await DataAPI.unsubscribe(subscription.id)
                    if saved.current == id { channels.removeSubscription(channel.id) }
                }
                channels.setFollowed(channel, false)
            }
        } catch let failure as DataAPI.Failure where ["subscriptionDuplicate", "subscriptionNotFound"].contains(failure.reason) {
            // Already done somewhere else: take over what YouTube has.
            await sync(olderThan: 0)
        } catch {
            report("Subscribe", error)
        }
    }
}
