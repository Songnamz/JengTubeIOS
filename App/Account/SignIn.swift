import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

/// Google's sign-in page and token server. Uses PKCE: an app like this has no client secret.
enum SignIn {
    /// From Google Cloud, the same project as the Android app. Public by design: every copy of the app holds it.
    static let clientId = "364105908876-904ahajg7furldb0l0kuqhrdmo5to01l.apps.googleusercontent.com"
    private static let scope = "https://www.googleapis.com/auth/youtube"
    /// Google's fixed address for this client. iOS hands it to the sign-in sheet, not to other apps.
    static var scheme: String { clientId.split(separator: ".").reversed().joined(separator: ".") }
    private static var redirect: String { scheme + ":/oauth2redirect" }

    struct Tokens {
        var access: String
        var expires: Date
        /// Only when signing in, not when renewing.
        var refresh: String?
    }

    enum Problem: LocalizedError {
        case cancelled
        case refused(String)
        case expired

        var errorDescription: String? {
            switch self {
            case .cancelled: return nil
            case .refused(let why): return tr("Google sign-in failed (%@)", why)
            case .expired: return tr("Google signed you out. Sign in again.")
            }
        }
    }

    // MARK: The sign-in sheet

    @MainActor private static var session: ASWebAuthenticationSession?
    @MainActor private static let anchor = Anchor()

    /// Shows Google's page, with its account picker, and returns the tokens.
    @MainActor
    static func run() async throws -> Tokens {
        let verifier = random()
        let state = random()
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let reply = Once(continuation)
            let new = ASWebAuthenticationSession(url: page(verifier: verifier, state: state), callbackURLScheme: scheme) { @Sendable url, error in
                if let url {
                    reply.finish(.success(url))
                } else if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin {
                    reply.finish(.failure(error))
                } else {
                    reply.finish(.failure(Problem.cancelled))
                }
            }
            new.presentationContextProvider = anchor
            session = new
            if !new.start() { reply.finish(.failure(Problem.refused("sheet"))) }
        }
        session = nil
        let answer = try code(in: callback, state: state)
        return try await token(["grant_type": "authorization_code", "code": answer, "code_verifier": verifier, "redirect_uri": redirect])
    }

    static func page(verifier: String, state: String) -> URL {
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: challenge(verifier)),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "prompt", value: "select_account"),
            URLQueryItem(name: "hl", value: I18n.shared.thai ? "th" : "en"),
        ]
        return comps.url!
    }

    /// The code in Google's answer. `state` proves it answers our own question.
    static func code(in callback: URL, state: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") { throw error == "access_denied" ? Problem.cancelled : Problem.refused(error) }
        guard value("state") == state, let code = value("code"), !code.isEmpty else { throw Problem.refused("state") }
        return code
    }

    static func challenge(_ verifier: String) -> String { urlSafe(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    /// Swift's own random numbers are safe for secrets.
    private static func random() -> String {
        urlSafe(Data((0..<32).map { _ in UInt8.random(in: 0...255) }))
    }

    private static func urlSafe(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: The token server

    static func renew(_ refresh: String) async throws -> Tokens {
        try await token(["grant_type": "refresh_token", "refresh_token": refresh])
    }

    private static func token(_ fields: [String: String]) async throws -> Tokens {
        var all = fields
        all["client_id"] = clientId
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let pairs: [String] = all.map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")
        }
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.httpBody = Data(pairs.joined(separator: "&").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? Node(data: data)) ?? Node(nil)
        guard status == 200, let access = json["access_token"].string else {
            let reason = json["error"].string ?? String(status)
            // Access was taken back, or not used for months.
            if reason == "invalid_grant", fields["refresh_token"] != nil { throw Problem.expired }
            throw Problem.refused(reason)
        }
        let seconds = (json["expires_in"].raw as? NSNumber)?.doubleValue ?? 3600
        return Tokens(access: access, expires: Date().addingTimeInterval(seconds), refresh: json["refresh_token"].string)
    }

    // MARK: Helpers

    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        @MainActor
        func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.compactMap(\.keyWindow).first ?? ASPresentationAnchor()
        }
    }

    /// A sheet that can't open may also call back; only the first answer counts.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?

        init(_ continuation: CheckedContinuation<URL, Error>) { self.continuation = continuation }

        func finish(_ result: Result<URL, Error>) {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(with: result)
        }
    }
}

/// What keeps each account signed in, by account id. Only in the iPhone's Keychain: never in a file,
/// a backup or the error log.
enum Secrets {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "xyz.jeng.jengtube.google",
        kSecAttrAccount as String: "refresh-tokens",
    ]

    static func load() -> [String: String] {
        var wanted = query
        wanted[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(wanted as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// false when iOS refuses (an app signed without Keychain access).
    static func save(_ tokens: [String: String]) -> Bool {
        if tokens.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        guard let data = try? JSONEncoder().encode(tokens) else { return false }
        // Readable after the first unlock, so new videos can be looked for in the background.
        let values: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        let full = query.merging(values) { _, new in new }
        return SecItemAdd(full as CFDictionary, nil) == errSecSuccess
    }
}
