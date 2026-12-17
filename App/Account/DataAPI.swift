import Foundation

enum Rating: String {
    case like, dislike, none
}

/// A channel you're subscribed to on YouTube.
struct Subscription: Codable, Hashable {
    /// YouTube's id of the subscription itself, needed to end it.
    var id: String
    var channel: ChannelRef
}

/// The YouTube Data API, with the signed-in account. Its free quota is 10,000 units a day, shared
/// with the Android app: reads cost 1; likes, subscribing and playlist changes cost 50.
enum DataAPI {
    struct Failure: LocalizedError {
        var status: Int
        var reason: String
        var message: String?

        var errorDescription: String? {
            switch reason {
            case "quotaExceeded": return tr("Today's YouTube API quota is used up. It resets at midnight Pacific time.")
            case "playlistItemsNotAccessible", "playlistNotFound": return tr("That playlist can't be opened.")
            default: return message ?? tr("YouTube answered with an error (%@)", String(status))
            }
        }
    }

    /// The id YouTube gives everyone's liked videos.
    static let liked = "LL"

    // MARK: Your channel

    /// The account's channel, or nil when it has none. `token`: before the account is saved.
    static func profile(token: String) async throws -> GoogleAccount.Account? {
        let item = try await answer("GET", "channels", ["part": "snippet", "mine": "true"], nil, token: token)["items"][0]
        guard let id = item["id"].string else { return nil }
        let snippet = item["snippet"]
        return GoogleAccount.Account(id: id, name: snippet["title"].string ?? "YouTube", handle: snippet["customUrl"].string, avatar: picture(snippet))
    }

    // MARK: Subscriptions

    static func subscriptions() async throws -> [Subscription] {
        var out: [Subscription] = []
        var page: String?
        repeat {
            let query: [String: String?] = ["part": "snippet", "mine": "true", "maxResults": "50", "order": "alphabetical", "pageToken": page]
            let json = try await send("GET", "subscriptions", query)
            out += json["items"].list.compactMap { subscription($0) }
            page = json["nextPageToken"].string
        } while page != nil && out.count < 1000
        return out
    }

    static func subscribe(_ channelId: String) async throws -> Subscription? {
        let resource: [String: Any] = ["kind": "youtube#channel", "channelId": channelId]
        let snippet: [String: Any] = ["resourceId": resource]
        return subscription(try await send("POST", "subscriptions", ["part": "snippet"], ["snippet": snippet]))
    }

    static func unsubscribe(_ subscriptionId: String) async throws {
        _ = try await send("DELETE", "subscriptions", ["id": subscriptionId])
    }

    static func subscription(_ item: Node) -> Subscription? {
        let snippet = item["snippet"]
        guard let id = item["id"].string, let channel = snippet["resourceId"]["channelId"].string, !channel.isEmpty else { return nil }
        return Subscription(id: id, channel: ChannelRef(id: channel, name: snippet["title"].string ?? "", avatar: picture(snippet)))
    }

    // MARK: Likes

    static func rating(_ videoId: String) async throws -> Rating {
        let json = try await send("GET", "videos/getRating", ["id": videoId])
        return Rating(rawValue: json["items"][0]["rating"].string ?? "") ?? Rating.none
    }

    static func rate(_ videoId: String, _ rating: Rating) async throws {
        _ = try await send("POST", "videos/rate", ["id": videoId, "rating": rating.rawValue])
    }

    // MARK: Playlists

    static func playlists() async throws -> [PlaylistRef] {
        var out: [PlaylistRef] = []
        var page: String?
        repeat {
            let query: [String: String?] = ["part": "snippet,contentDetails", "mine": "true", "maxResults": "50", "pageToken": page]
            let json = try await send("GET", "playlists", query)
            out += json["items"].list.compactMap { playlist($0) }
            page = json["nextPageToken"].string
        } while page != nil && out.count < 500
        return out
    }

    static func createPlaylist(_ title: String) async throws -> PlaylistRef? {
        let body: [String: Any] = ["snippet": ["title": title], "status": ["privacyStatus": "private"]]
        return playlist(try await send("POST", "playlists", ["part": "snippet,status"], body))
    }

    static func add(_ videoId: String, to playlistId: String) async throws {
        let resource: [String: Any] = ["kind": "youtube#video", "videoId": videoId]
        let snippet: [String: Any] = ["playlistId": playlistId, "resourceId": resource]
        _ = try await send("POST", "playlistItems", ["part": "snippet"], ["snippet": snippet])
    }

    static func playlist(_ item: Node) -> PlaylistRef? {
        guard let id = item["id"].string else { return nil }
        let count = (item["contentDetails"]["itemCount"].raw as? NSNumber)?.intValue ?? 0
        return PlaylistRef(id: id, title: item["snippet"]["title"].string ?? "", thumbnailURL: count > 0 ? picture(item["snippet"]) : nil,
                           countText: tr("%@ videos", String(count)), mine: true)
    }

    /// Part of one of your own playlists, which may be private, or of your liked videos.
    static func videos(in playlistId: String, page: String? = nil) async throws -> (videos: [VideoItem], more: PlaylistPage.More?) {
        let parts = "snippet,contentDetails,statistics"
        if playlistId == liked {
            let query: [String: String?] = ["part": parts, "myRating": "like", "maxResults": "50", "pageToken": page]
            let json = try await send("GET", "videos", query)
            return (videos: json["items"].list.compactMap { video($0) }, more: more(json, playlistId))
        }
        let query: [String: String?] = ["part": "contentDetails", "playlistId": playlistId, "maxResults": "50", "pageToken": page]
        let json = try await send("GET", "playlistItems", query)
        let ids = json["items"].list.compactMap { $0["contentDetails"]["videoId"].string }
        guard !ids.isEmpty else { return (videos: [], more: more(json, playlistId)) }
        // The list itself has no lengths or views. Deleted videos are missing from this answer.
        let details = try await send("GET", "videos", ["part": parts, "id": ids.joined(separator: ","), "maxResults": "50"])
        var found: [String: VideoItem] = [:]
        for item in details["items"].list {
            if let v = video(item) { found[v.id] = v }
        }
        return (videos: YouTubeService.unique(ids.compactMap { found[$0] }), more: more(json, playlistId))
    }

    private static func more(_ json: Node, _ playlistId: String) -> PlaylistPage.More? {
        json["nextPageToken"].string.map { PlaylistPage.More.mine(id: playlistId, page: $0) }
    }

    static func video(_ item: Node) -> VideoItem? {
        guard let id = item["id"].string else { return nil }
        let snippet = item["snippet"]
        var video = VideoItem(id: id, title: snippet["title"].string ?? "")
        video.thumbnailURL = picture(snippet)
        video.channelName = snippet["channelTitle"].string ?? ""
        video.channelId = snippet["channelId"].string
        video.durationSeconds = seconds(item["contentDetails"]["duration"].string ?? "")
        video.isLive = snippet["liveBroadcastContent"].string == "live"
        if let text = item["statistics"]["viewCount"].string, let views = Int(text) {
            video.viewsText = tr("%@ views", Format.count(views))
        }
        if let text = snippet["publishedAt"].string, let date = ISO8601DateFormatter().date(from: text) {
            video.publishedAt = date
            video.uploadedText = Format.ago(date)
        }
        return video
    }

    /// "P1DT2H3M4S" in seconds.
    static func seconds(_ duration: String) -> Int {
        var total = 0
        var number = 0
        for c in duration {
            if let digit = c.wholeNumberValue {
                number = number * 10 + digit
                continue
            }
            switch c {
            case "D": total += number * 86_400
            case "H": total += number * 3600
            case "M": total += number * 60
            case "S": total += number
            default: break
            }
            number = 0
        }
        return total
    }

    private static func picture(_ snippet: Node) -> String? {
        for size in ["high", "medium", "standard", "default"] {
            if let url = snippet["thumbnails"][size]["url"].string, !url.isEmpty { return url }
        }
        return nil
    }

    // MARK: Requests

    private static func send(_ method: String, _ path: String, _ query: [String: String?], _ body: [String: Any]? = nil) async throws -> Node {
        let token = try await GoogleAccount.shared.accessToken()
        do {
            return try await answer(method, path, query, body, token: token)
        } catch let failure as Failure where failure.status == 401 {
            let new = try await GoogleAccount.shared.accessToken(instead: token)
            return try await answer(method, path, query, body, token: new)
        }
    }

    private static func answer(_ method: String, _ path: String, _ query: [String: String?], _ body: [String: Any]?, token: String) async throws -> Node {
        var comps = URLComponents(string: "https://www.googleapis.com/youtube/v3/" + path)!
        var items: [URLQueryItem] = []
        for (name, value) in query {
            if let value { items.append(URLQueryItem(name: name, value: value)) }
        }
        comps.queryItems = items
        // A "+" would be read as a space.
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: comps.url!)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw failure(status, data) }
        return data.isEmpty ? Node(nil) : try Node(data: data)
    }

    static func failure(_ status: Int, _ data: Data) -> Failure {
        let error = ((try? Node(data: data)) ?? Node(nil))["error"]
        return Failure(status: status, reason: error["errors"][0]["reason"].string ?? "", message: error["message"].string)
    }
}
