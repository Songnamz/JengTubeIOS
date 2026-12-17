import Foundation
import Observation
import UIKit

/// New versions from this repo's GitHub Releases. iOS doesn't let an app install anything itself, so
/// the update is handed to KSign, which downloads, signs and installs it over this one.
@MainActor @Observable
final class Updater {
    static let shared = Updater()

    struct Release: Equatable {
        var version: String
        var notes: String
        var ipa: URL
        var bytes: Int
    }

    private(set) var checking = false
    /// Shown as a question until answered.
    var offered: Release?
    /// The newest version, when it's newer than this one. Stays after "Later", for Settings.
    private(set) var available: Release?
    @ObservationIgnored private var lastCheck = Date.distantPast
    /// "Later" was tapped for this version (until the app restarts).
    @ObservationIgnored private var postponed: String?

    private init() {}

    var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// When the app comes to the front: not more than every 6 hours, and without a word if it fails.
    func checkIfDue() async {
        guard Date().timeIntervalSince(lastCheck) > 6 * 3600 else { return }
        guard let found = try? await find(), found.version != postponed else { return }
        offered = found
    }

    /// Asked for in Settings: always answers.
    func check() async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            if let found = try await find() { offered = found } else { PlayerController.shared.show(tr("You have the latest JengTube.")) }
        } catch {
            ErrorLog.shared.add("Update", error)
            PlayerController.shared.show(error.localizedDescription)
        }
    }

    func later() {
        postponed = offered?.version
        offered = nil
    }

    func install(_ release: Release) {
        offered = nil
        let app = UIApplication.shared
        app.open(Self.handOff(release.ipa)) { opened in
            // KSign isn't on this phone: get the file, for whichever app signs it.
            if !opened { app.open(release.ipa) }
        }
    }

    /// The newest release, or nil when this is it.
    private func find() async throws -> Release? {
        // A download link, not api.github.com: that one allows few requests for a shared address.
        var request = URLRequest(url: URL(string: "https://github.com/Songnamz/JengTubeIOS/releases/latest/download/apps.json")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let latest = Self.parse(data) else { throw URLError(.badServerResponse) }
        lastCheck = Date()
        available = Self.isNewer(latest.version, than: current) ? latest : nil
        return available
    }

    /// The file the build publishes for SideStore and AltStore.
    nonisolated static func parse(_ data: Data) -> Release? {
        guard let root = try? Node(data: data) else { return nil }
        let newest = root["apps"][0]["versions"][0]
        guard let version = newest["version"].string, let ipa = newest["downloadURL"].string.flatMap({ URL(string: $0) }), ipa.scheme == "https" else { return nil }
        return Release(version: version, notes: newest["localizedDescription"].string ?? "", ipa: ipa, bytes: (newest["size"].raw as? NSNumber)?.intValue ?? 0)
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    nonisolated static func handOff(_ ipa: URL) -> URL { URL(string: "ksign://install/" + ipa.absoluteString) ?? ipa }
}
