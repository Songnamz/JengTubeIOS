import Foundation
import UIKit

/// New versions from this repo's GitHub Releases. iOS doesn't let an app install anything itself, so
/// the update is handed to an installer on the phone (TrollStore, KSign, Scarlet…), or shared as a file.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    struct Release: Equatable {
        var version: String
        var notes: String
        var ipa: URL
        var bytes: Int
    }

    @Published private(set) var checking = false
    /// Shown as a question until answered.
    @Published var offered: Release?
    /// The newest version, when it's newer than this one. Stays after "Later", for Settings.
    @Published private(set) var available: Release?
    private var lastCheck = Date.distantPast
    /// "Later" was tapped for this version (until the app restarts).
    private var postponed: String?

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

    /// An app that installs IPAs, and the link that hands it one. Every scheme here is also listed under
    /// LSApplicationQueriesSchemes in project.yml, or iOS says it isn't there.
    enum Installer: String, CaseIterable {
        case trollStore = "TrollStore", kSign = "KSign", scarlet = "Scarlet", eSign = "ESign", feather = "Feather", sideStore = "SideStore", altStore = "AltStore"

        var name: String { rawValue }

        var scheme: String {
            switch self {
            case .trollStore: return "apple-magnifier"
            case .kSign: return "ksign"
            case .scarlet: return "scarlet"
            case .eSign: return "esign"
            case .feather: return "feather"
            case .sideStore: return "sidestore"
            case .altStore: return "altstore"
            }
        }

        func url(for ipa: URL) -> URL? {
            let plain = ipa.absoluteString, query = Updater.encoded(ipa)
            switch self {
            case .trollStore: return URL(string: "apple-magnifier://install?url=" + query)
            case .kSign: return URL(string: "ksign://install/" + plain)
            case .scarlet: return URL(string: "scarlet://install=" + plain)
            case .eSign: return URL(string: "esign://install?url=" + query)
            case .feather: return URL(string: "feather://install/" + plain)
            case .sideStore: return URL(string: "sidestore://install?url=" + query)
            case .altStore: return URL(string: "altstore://install?url=" + query)
            }
        }
    }

    nonisolated static func encoded(_ url: URL) -> String {
        url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? url.absoluteString
    }

    @Published private(set) var downloading = false

    /// Asks which installer on this phone gets the update. With none, the IPA is downloaded and shared.
    func install(_ release: Release) {
        offered = nil
        let app = UIApplication.shared
        let found = Installer.allCases.filter { i in
            guard let probe = URL(string: i.scheme + "://") else { return false }
            return app.canOpenURL(probe)
        }
        let sheet = UIAlertController(title: tr("Update to %@", release.version), message: tr("Install it with:"), preferredStyle: .actionSheet)
        for installer in found {
            sheet.addAction(UIAlertAction(title: installer.name, style: .default) { [weak self] _ in
                guard let url = installer.url(for: release.ipa) else { return }
                app.open(url) { opened in if !opened { self?.share(release) } }
            })
        }
        sheet.addAction(UIAlertAction(title: tr("Download and open in another app"), style: .default) { [weak self] _ in self?.share(release) })
        sheet.addAction(UIAlertAction(title: tr("Cancel"), style: .cancel))
        // From an alert or a menu, it has to close first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard let top = topViewController() else { return }
            sheet.popoverPresentationController?.sourceView = top.view
            top.present(sheet, animated: true)
        }
    }

    /// Downloads the IPA here, then the share sheet offers it to whichever app signs it.
    func share(_ release: Release) {
        guard !downloading else { return }
        downloading = true
        PlayerController.shared.show(tr("Downloading JengTube %@…", release.version))
        Task {
            defer { self.downloading = false }
            do {
                let (temp, response) = try await URLSession.shared.download(from: release.ipa)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("JengTube-\(release.version).ipa")
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: temp, to: file)
                presentShareSheet(file)
            } catch {
                ErrorLog.shared.add("Update download", error)
                PlayerController.shared.show(error.localizedDescription)
            }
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
}
