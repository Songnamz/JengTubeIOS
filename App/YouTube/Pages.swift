import Foundation

// MARK: - Search

/// YouTube's search filters (the "Filters" sheet on youtube.com).
struct SearchFilters: Hashable {
    enum Kind: Int, CaseIterable { case all = 0, videos = 1, channels = 2, playlists = 3 }
    enum Length: Int, CaseIterable { case any = 0, under4 = 1, from4To20 = 3, over20 = 2 }
    enum Uploaded: Int, CaseIterable { case any = 0, hour = 1, today = 2, week = 3, month = 4, year = 5 }
    enum Sort: Int, CaseIterable { case relevance = 0, date = 2, views = 3, rating = 1 }

    var kind = Kind.all
    var length = Length.any
    var uploaded = Uploaded.any
    var sort = Sort.relevance

    /// Length and upload date only apply to videos.
    var effective: SearchFilters {
        kind == .channels || kind == .playlists ? SearchFilters(kind: kind, sort: sort) : self
    }

    var activeCount: Int {
        let f = effective
        return [f.kind != .all, f.length != .any, f.uploaded != .any, f.sort != .relevance].filter { $0 }.count
    }

    /// The "sp" parameter: a small protobuf message in base64. Field 1 = sort; field 2 = {1: upload
    /// date, 2: type, 3: length}; field 30 = 1 (as NewPipe sends). nil without filters.
    var parameter: String? {
        guard activeCount > 0 else { return nil }
        let f = effective
        func field(_ number: UInt8, _ value: Int) -> [UInt8] { value == 0 ? [] : [number << 3, UInt8(value)] }
        let inner = field(1, f.uploaded.rawValue) + field(2, f.kind.rawValue) + field(3, f.length.rawValue)
        var out = field(1, f.sort.rawValue)
        if !inner.isEmpty { out += [0x12, UInt8(inner.count)] + inner }
        out += [0xF0, 0x01, 0x01]
        // YouTube ignores the filters when there's a "/" or "+" in it.
        return Data(out).base64EncodedString().replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
    }

    /// Only what is live right now.
    static let liveNow = "EgJAAQ=="
}

enum SearchResult: Identifiable {
    case video(VideoItem), channel(ChannelRef), playlist(PlaylistRef)

    var id: String {
        switch self {
        case .video(let v): return "v-" + v.id
        case .channel(let c): return "c-" + c.id
        case .playlist(let p): return "p-" + p.id
        }
    }
}

struct SearchPage {
    var results: [SearchResult]
    var token: String?
    var hasMore: Bool { token != nil }
    var videos: [VideoItem] { results.compactMap { if case .video(let v) = $0 { return v } else { return nil } } }

    /// This page with the next one's results after it. nil (it failed): no more.
    func adding(_ next: SearchPage?) -> SearchPage {
        var known = Set(results.map(\.id))
        let fresh = (next?.results ?? []).filter { known.insert($0.id).inserted }
        return SearchPage(results: results + fresh, token: fresh.isEmpty ? nil : next?.token)
    }
}

// MARK: - Playlists

struct PlaylistPage {
    /// Where the rest of the list is.
    enum More: Equatable {
        case token(String)
        /// A mix continues from its last video.
        case mix(id: String, after: String, index: Int)
        /// One of your own playlists.
        case mine(id: String, page: String)
    }

    var id: String
    var title = ""
    var owner: ChannelRef?
    /// "13 videos · 1,234 views"
    var facts = ""
    var summary = ""
    var videos: [VideoItem] = []
    var more: More?
}

// MARK: - Channels

struct ChannelTab: Hashable, Identifiable {
    /// In the order they're shown.
    enum Kind: String, CaseIterable {
        case home, videos, shorts, live, releases, podcasts, playlists, posts

        var label: String {
            switch self {
            case .home: return "Home"
            case .videos: return "Videos"
            case .shorts: return "Shorts"
            case .live: return "Live"
            case .releases: return "Releases"
            case .podcasts: return "Podcasts"
            case .playlists: return "Playlists"
            case .posts: return "Posts"
            }
        }

        /// The end of the tab's address, which is the same in every language.
        fileprivate var paths: [String] {
            switch self {
            case .home: return ["featured", "home"]
            case .live: return ["streams"]
            case .posts: return ["posts", "community"]
            default: return [rawValue]
            }
        }
    }

    var kind: Kind
    fileprivate var params: String
    var id: String { kind.rawValue }
}

struct ChannelPage {
    var ref: ChannelRef
    var banner: String?
    /// "@name · 21.5M subscribers · 1.8K videos"
    var facts: String
    var summary: String
    var tabs: [ChannelTab]
}

/// One row of a channel's Home tab.
struct ChannelShelf: Identifiable {
    var id: Int
    var title: String
    var videos: [VideoItem] = []
    var shorts: [VideoItem] = []
    var playlists: [PlaylistRef] = []
    /// The playlist this row is taken from, if it is one.
    var playlistId: String?
    /// The single video at the top of the page.
    var featured = false
}

struct ChannelPost: Identifiable {
    var id: String
    var author: String
    var avatar: String?
    var text: String
    var published: String?
    var likes: String?
    var comments: String?
    var images: [String] = []
    var video: VideoItem?
    var playlist: PlaylistRef?
    var pollChoices: [String] = []
    var pollVotes: String?
    /// The post this one shares (never more than one).
    var shared: [ChannelPost] = []
}

/// What a tab holds: each kind fills in its own list.
struct ChannelTabContent {
    var videos: [VideoItem] = []
    var playlists: [PlaylistRef] = []
    var shelves: [ChannelShelf] = []
    var posts: [ChannelPost] = []
    var next: String?

    var isEmpty: Bool { videos.isEmpty && playlists.isEmpty && shelves.isEmpty && posts.isEmpty }

    func adding(_ more: ChannelTabContent) -> ChannelTabContent {
        var all = self
        let before = videos.count + playlists.count + posts.count
        all.videos = YouTubeService.unique(videos + more.videos)
        let lists = Set(playlists.map(\.id)), known = Set(posts.map(\.id))
        all.playlists += more.playlists.filter { !lists.contains($0.id) }
        all.posts += more.posts.filter { !known.contains($0.id) }
        // Nothing new: that was the end.
        all.next = all.videos.count + all.playlists.count + all.posts.count > before ? more.next : nil
        return all
    }
}

// MARK: - Live chat

struct ChatMessage: Identifiable, Hashable {
    var id: String
    var author: String
    var avatar: String?
    var text: String
    var byOwner: Bool
}

// MARK: - Reading them

extension YouTubeService {
    // MARK: Search

    static func search(_ query: String, filters: SearchFilters = SearchFilters()) async throws -> SearchPage {
        try await search(query, parameter: filters.parameter)
    }

    static func search(_ query: String, parameter: String?) async throws -> SearchPage {
        var body: [String: Any] = ["query": query]
        if let parameter { body["params"] = parameter }
        return readSearch(try await InnerTube.post("search", body))
    }

    static func more(_ page: SearchPage) async throws -> SearchPage {
        guard let token = page.token else { return SearchPage(results: []) }
        return readSearch(try await InnerTube.post("search", ["continuation": token]))
    }

    static func readSearch(_ r: Node) -> SearchPage {
        let first = r["contents"]["twoColumnSearchResultsRenderer"]["primaryContents"]["sectionListRenderer"]["contents"].list
        let later = r["onResponseReceivedCommands"].list.flatMap { $0["appendContinuationItemsAction"]["continuationItems"].list }
        let sections = first + later
        let results = sections.flatMap { $0["itemSectionRenderer"]["contents"].list }.compactMap { node -> SearchResult? in
            switch PageReader.item(node) {
            case .video(let v): return .video(v)
            case .channel(let c): return .channel(c)
            case .playlist(let p): return .playlist(p)
            case .short, nil: return nil
            }
        }
        var seen = Set<String>()
        return SearchPage(results: results.filter { seen.insert($0.id).inserted }, token: sections.compactMap { PageReader.continuation($0) }.first)
    }

    // MARK: Playlists and mixes

    /// A playlist, album or mix with its first videos. `seed`: the video a mix starts with.
    static func playlist(_ id: String, seed: String? = nil) async throws -> PlaylistPage {
        if PlaylistRef.isMix(id) {
            guard let video = seed ?? PlaylistRef.seed(id) else { throw URLError(.badURL) }
            return try await mix(id, video: video, index: nil)
        }
        return readPlaylist(try await InnerTube.post("browse", ["browseId": "VL" + id]), id: id)
    }

    static func more(_ more: PlaylistPage.More) async throws -> (videos: [VideoItem], more: PlaylistPage.More?) {
        switch more {
        case .token(let token):
            let found = PageReader.collect(try await InnerTube.post("browse", ["continuation": token])["onResponseReceivedActions"])
            return (videos: found.items.compactMap(\.anyVideo), more: found.next.map { .token($0) })
        case .mix(let id, let after, let index):
            let page = try await mix(id, video: after, index: index)
            return (videos: page.videos, more: page.more)
        case .mine(let id, let page):
            return try await DataAPI.videos(in: id, page: page)
        }
    }

    static func readPlaylist(_ r: Node, id: String) -> PlaylistPage {
        var page = PlaylistPage(id: id)
        let meta = r["metadata"]["playlistMetadataRenderer"]
        let header = r["header"]["pageHeaderRenderer"]
        let older = r["header"]["playlistHeaderRenderer"]
        page.title = header["pageTitle"].text ?? meta["title"].text ?? older["title"].text ?? ""
        page.summary = meta["description"].text ?? ""

        let rows = header["content"]["pageHeaderViewModel"]["metadata"]["contentMetadataViewModel"]["metadataRows"].list
        if let stack = Node(rows.map { $0.raw ?? NSNull() }).first("avatarStackViewModel"), let name = stack["text"].text {
            if let channel = stack.first("browseId")?.string, channel.hasPrefix("UC") {
                page.owner = ChannelRef(id: channel, name: name, avatar: stack["avatars"].first("sources")?.picture(240))
            }
        } else if let name = older["ownerText"].text, let channel = PageReader.channelId(older["ownerText"]["runs"][0]["navigationEndpoint"]) {
            page.owner = ChannelRef(id: channel, name: name)
        }
        let facts = rows.flatMap { $0["metadataParts"].list }.compactMap { $0["text"].text }
        page.facts = (facts.isEmpty ? [older["numVideosText"].text, older["viewCountText"].text].compactMap { $0 } : facts).joined(separator: " · ")

        let found = PageReader.collect(r["contents"])
        page.videos = unique(found.items.compactMap(\.anyVideo))
        page.more = found.next.map { .token($0) }
        return page
    }

    private static func mix(_ id: String, video: String, index: Int?) async throws -> PlaylistPage {
        var body: [String: Any] = ["videoId": video, "playlistId": id]
        if let index { body["playlistIndex"] = index }
        return readMix(try await InnerTube.post("next", body), id: id, offset: index ?? 0)
    }

    static func readMix(_ r: Node, id: String, offset: Int) -> PlaylistPage {
        let list = r["contents"]["twoColumnWatchNextResults"]["playlist"]["playlist"]
        var page = PlaylistPage(id: id, title: list["title"].text ?? "")
        page.videos = unique(PageReader.collect(list["contents"]).items.compactMap(\.anyVideo))
        if page.videos.count > 1, let last = page.videos.last {
            page.more = .mix(id: id, after: last.id, index: offset + page.videos.count)
        }
        return page
    }

    // MARK: Channels

    /// A channel's header and which tabs it has. What's in them is loaded with `tab`.
    static func channel(_ id: String) async throws -> ChannelPage {
        readChannel(try await InnerTube.post("browse", ["browseId": id]), id: id)
    }

    static func readChannel(_ r: Node, id: String) -> ChannelPage {
        let meta = r["metadata"]["channelMetadataRenderer"]
        let header = r["header"]["pageHeaderRenderer"]
        let view = header["content"]["pageHeaderViewModel"]
        let facts = view["metadata"]["contentMetadataViewModel"]["metadataRows"].list
            .flatMap { $0["metadataParts"].list }.compactMap { $0["text"].text }
        let found = r["contents"]["twoColumnBrowseResultsRenderer"]["tabs"].list.map { $0["tabRenderer"]["endpoint"] }
        let tabs = ChannelTab.Kind.allCases.compactMap { kind -> ChannelTab? in
            for endpoint in found {
                let path = endpoint["commandMetadata"]["webCommandMetadata"]["url"].string?.split(separator: "/").last.map(String.init) ?? ""
                if kind.paths.contains(path), let params = endpoint["browseEndpoint"]["params"].string { return ChannelTab(kind: kind, params: params) }
            }
            return nil
        }
        return ChannelPage(
            ref: ChannelRef(id: id, name: meta["title"].text ?? header["pageTitle"].text ?? "", avatar: meta["avatar"]["thumbnails"].picture(1000)),
            banner: view["banner"]["imageBannerViewModel"]["image"]["sources"].picture(250),
            facts: facts.joined(separator: " · "), summary: meta["description"].text ?? "", tabs: tabs
        )
    }

    /// What's in a channel's tab: the first page, or the one `next` points to.
    static func tab(_ tab: ChannelTab, of channel: ChannelRef, next: String? = nil) async throws -> ChannelTabContent {
        var body: [String: Any] = ["browseId": channel.id, "params": tab.params]
        if let next { body = ["continuation": next] }
        return readTab(try await InnerTube.post("browse", body), tab.kind, of: channel)
    }

    static func readTab(_ r: Node, _ kind: ChannelTab.Kind, of channel: ChannelRef) -> ChannelTabContent {
        // Only the open tab comes with something in it.
        let open = r["contents"]["twoColumnBrowseResultsRenderer"]["tabs"].list.map { $0["tabRenderer"]["content"] }.first { $0.exists }
        let parts = [open, r["onResponseReceivedActions"], r["onResponseReceivedEndpoints"]].compactMap { $0 }.filter(\.exists)
        var content = ChannelTabContent()
        switch kind {
        case .home:
            content.shelves = shelves(open ?? Node(nil), of: channel)
        case .posts:
            for part in parts { readPosts(part, &content) }
        default:
            for part in parts {
                let found = PageReader.collect(part)
                content.videos += found.items.compactMap { kind == .shorts ? $0.anyVideo : $0.video }
                content.playlists += found.items.compactMap(\.playlist)
                content.next = found.next ?? content.next
            }
            content.videos = unique(own(content.videos, channel))
        }
        return content
    }

    /// Videos on a channel's own page come without its name.
    private static func own(_ list: [VideoItem], _ channel: ChannelRef) -> [VideoItem] {
        list.map { v in
            var v = v
            if v.channelName.isEmpty { v.channelName = channel.name }
            if v.channelId == nil, v.channelName == channel.name { v.channelId = channel.id }
            if v.channelId == channel.id { v.channelAvatar = channel.avatar ?? v.channelAvatar }
            return v
        }
    }

    private static func shelves(_ content: Node, of channel: ChannelRef) -> [ChannelShelf] {
        let sections = content["sectionListRenderer"]["contents"].list.flatMap { section -> [Node] in
            let inner = section["itemSectionRenderer"]["contents"].list
            return inner.isEmpty ? [section] : inner
        }
        let rich = content["richGridRenderer"]["contents"].list.map { $0["richSectionRenderer"]["content"] }
        var out: [ChannelShelf] = []
        for row in sections + rich {
            let top = row["channelVideoPlayerRenderer"]
            if let id = top["videoId"].string {
                var video = VideoItem(id: id, title: top["title"].text ?? "")
                video.viewsText = top["viewCountText"].text
                video.uploadedText = top["publishedTimeText"].text
                out.append(ChannelShelf(id: out.count, title: "", videos: own([video], channel), featured: true))
                continue
            }
            let shelf = ["shelfRenderer", "reelShelfRenderer", "richShelfRenderer", "channelFeaturedContentRenderer"].map { row[$0] }.first { $0.exists } ?? Node(nil)
            guard shelf.exists else { continue }
            let holders = ["horizontalListRenderer", "expandedShelfContentsRenderer", "gridRenderer", "verticalListRenderer"]
            let nodes = shelf["items"].list + shelf["contents"].list + holders.flatMap { shelf["content"][$0]["items"].list }
            let items = nodes.compactMap { PageReader.item($0) }
            var found = ChannelShelf(id: out.count, title: shelf["title"].text ?? "")
            found.videos = own(unique(items.compactMap(\.video)), channel)
            found.shorts = own(unique(items.compactMap(\.short)), channel)
            found.playlists = items.compactMap(\.playlist)
            let target = shelf["endpoint"]["browseEndpoint"]["browseId"].string
                ?? shelf["title"]["runs"][0]["navigationEndpoint"]["browseEndpoint"]["browseId"].string
            if let target, target.hasPrefix("VL") { found.playlistId = String(target.dropFirst(2)) }
            if !found.videos.isEmpty || !found.shorts.isEmpty || !found.playlists.isEmpty { out.append(found) }
        }
        return out
    }

    private static func readPosts(_ node: Node, _ content: inout ChannelTabContent) {
        if node["backstagePostThreadRenderer"].exists {
            if let found = post(node["backstagePostThreadRenderer"]["post"]) { content.posts.append(found) }
        } else if let token = PageReader.continuation(node) {
            content.next = token
        } else {
            for child in node.list + node.values { readPosts(child, &content) }
        }
    }

    private static func post(_ holder: Node) -> ChannelPost? {
        let sharing = holder["sharedPostRenderer"]
        if let id = sharing["postId"].string {
            return ChannelPost(id: id, author: sharing["displayName"].text ?? "", avatar: sharing["thumbnail"]["thumbnails"].picture(240),
                               text: sharing["content"].text ?? "", published: sharing["publishedTimeText"].text,
                               shared: post(sharing["originalPost"]).map { [$0] } ?? [])
        }
        let p = holder["backstagePostRenderer"]
        guard let id = p["postId"].string else { return nil }
        let attachment = p["backstageAttachment"]
        let images = attachment["postMultiImageRenderer"]["images"].list + [attachment]
        let poll = attachment["pollRenderer"].exists ? attachment["pollRenderer"] : attachment["quizRenderer"]
        let item = PageReader.item(attachment)
        return ChannelPost(
            id: id, author: p["authorText"].text ?? "", avatar: p["authorThumbnail"]["thumbnails"].picture(240),
            text: p["contentText"].text ?? "", published: p["publishedTimeText"].text, likes: p["voteCount"].text,
            comments: p["actionButtons"]["commentActionButtonsRenderer"]["replyButton"]["buttonRenderer"]["text"].text,
            images: images.compactMap { $0["backstageImageRenderer"]["image"]["thumbnails"].picture(1280) },
            video: item?.anyVideo, playlist: item?.playlist,
            pollChoices: poll["choices"].list.compactMap { $0["text"].text }, pollVotes: poll["totalVotes"].text
        )
    }

    /// The channel behind an address like youtube.com/@name. nil when it isn't one.
    static func resolveChannel(_ url: String) async throws -> ChannelRef? {
        let r = try await InnerTube.post("navigation/resolve_url", ["url": url])
        return PageReader.channelId(r["endpoint"]).map { ChannelRef(id: $0, name: "") }
    }

    // MARK: Live chat

    /// Where a live stream's chat starts. nil when it has none, or the stream is over.
    static func liveChatStart(_ videoId: String) async throws -> String? {
        let r = try await InnerTube.post("next", ["videoId": videoId])
        let chat = r["contents"]["twoColumnWatchNextResults"]["conversationBar"]["liveChatRenderer"]
        if (chat["isReplay"].raw as? NSNumber)?.boolValue == true { return nil }
        return chat["continuations"][0]["reloadContinuationData"]["continuation"].string
    }

    /// Messages in the order they were written, and where the next ones will be.
    static func liveChat(_ token: String) async throws -> (messages: [ChatMessage], next: String?) {
        readChat(try await InnerTube.post("live_chat/get_live_chat", ["continuation": token]))
    }

    static func readChat(_ r: Node) -> (messages: [ChatMessage], next: String?) {
        let chat = r["continuationContents"]["liveChatContinuation"]
        let messages = chat["actions"].list.compactMap { action -> ChatMessage? in
            let item = action["addChatItemAction"]["item"]
            let m = item["liveChatTextMessageRenderer"].exists ? item["liveChatTextMessageRenderer"] : item["liveChatPaidMessageRenderer"]
            guard let id = m["id"].string else { return nil }
            // Emoji come between the words; YouTube's own ones only have a name like ":wave:".
            let words = m["message"]["runs"].list.map { run -> String in
                if let text = run["text"].string { return text }
                let emoji = run["emoji"]
                let custom = (emoji["isCustomEmoji"].raw as? NSNumber)?.boolValue == true
                return (custom ? emoji["shortcuts"][0].string : emoji["emojiId"].string) ?? ""
            }
            let text = [m["purchaseAmountText"].text, words.joined()].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ")
            guard !text.isEmpty else { return nil }
            let badges = m["authorBadges"].list.map { $0["liveChatAuthorBadgeRenderer"]["icon"]["iconType"].string }
            return ChatMessage(id: id, author: m["authorName"].text ?? "", avatar: m["authorPhoto"]["thumbnails"].picture(96),
                               text: text, byOwner: badges.contains("OWNER"))
        }
        let next = chat["continuations"][0]
        let token = ["invalidationContinuationData", "timedContinuationData", "reloadContinuationData"].compactMap { next[$0]["continuation"].string }.first
        return (messages: messages, next: token)
    }
}
