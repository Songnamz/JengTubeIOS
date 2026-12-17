import Foundation

/// One value in YouTube's JSON. Anything missing is just empty, so reading never crashes.
struct Node {
    let raw: Any?

    init(_ raw: Any?) { self.raw = raw }

    init(data: Data) throws { raw = try JSONSerialization.jsonObject(with: data) }

    subscript(_ key: String) -> Node { Node((raw as? NSDictionary)?[key]) }

    subscript(_ index: Int) -> Node {
        guard let array = raw as? NSArray, index >= 0, index < array.count else { return Node(nil) }
        return Node(array[index])
    }

    var exists: Bool { raw != nil }
    var list: [Node] { (raw as? NSArray)?.map { Node($0) } ?? [] }
    var values: [Node] { (raw as? NSDictionary)?.allValues.map { Node($0) } ?? [] }
    var string: String? { raw as? String }

    /// A text in any of YouTube's forms: plain, "simpleText", "runs" or "content".
    var text: String? {
        if let s = string { return s.isEmpty ? nil : s }
        if let s = self["simpleText"].string ?? self["content"].string { return s.isEmpty ? nil : s }
        let joined = self["runs"].list.compactMap { $0["text"].string }.joined()
        return joined.isEmpty ? nil : joined
    }

    /// The first thing under `key`, however deep it is.
    func first(_ key: String) -> Node? {
        if let dict = raw as? NSDictionary {
            if let found = dict[key] { return Node(found) }
            for value in dict.allValues {
                if let found = Node(value).first(key) { return found }
            }
        } else if let array = raw as? NSArray {
            for value in array {
                if let found = Node(value).first(key) { return found }
            }
        }
        return nil
    }

    /// The largest picture not taller than `height`, else whatever exists. For a list of sizes.
    func picture(_ height: Int) -> String? {
        let all = list.compactMap { n -> (url: String, height: Int)? in
            guard let url = n["url"].string, !url.isEmpty else { return nil }
            // Some addresses come as "//yt3.ggpht.com/…".
            return (url: url.hasPrefix("//") ? "https:" + url : url, height: (n["height"].raw as? NSNumber)?.intValue ?? 0)
        }
        let fitting = all.filter { $0.height <= height }
        return (fitting.max { $0.height < $1.height } ?? all.min { $0.height < $1.height })?.url
    }
}

/// The requests youtube.com itself makes, for what the YouTubeBrowse package doesn't cover.
enum InnerTube {
    struct Refused: LocalizedError {
        var status: Int
        var errorDescription: String? { tr("YouTube answered with an error (%@)", String(status)) }
    }

    /// Any version from the last year or so works. Raise it if every request here fails.
    private static let version = "2.20260101.00.00"

    static func post(_ endpoint: String, _ body: [String: Any]) async throws -> Node {
        let client: [String: Any] = [
            "clientName": "WEB", "clientVersion": version,
            "hl": I18n.shared.thai ? "th" : "en", "gl": Locale.current.region?.identifier ?? "US",
        ]
        var full = body
        full["context"] = ["client": client]
        var request = URLRequest(url: URL(string: "https://www.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false")!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: full)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("1", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Refused(status: status) }
        return try Node(data: data)
    }
}
