import Foundation
import YouTubeBrowse

struct CommentItem: Identifiable, Hashable {
    var id: String
    var author: String
    var avatar: String?
    var channelId: String?
    var text: String
    var likes: String?
    var published: String?
    var replyCount: String?
    var repliesToken: String?
    var hearted: Bool
}

struct Chapter: Hashable, Identifiable {
    var title: String
    var start: Double
    var id: Double { start }
}

struct VideoDetails {
    var title: String?
    var views: String?
    var published: String?
    var likes: String?
    var channel: ChannelRef?
    var subscribers: String?
    var description = ""
    var chapters: [Chapter] = []
    var related: [VideoItem] = []
    var commentsToken: String?
    var commentsCount: String?
}

struct CaptionTrack: Hashable, Identifiable {
    var language: String
    var name: String
    var url: URL
    var translated: Bool
    var automatic: Bool
    var id: String { "\(language)|\(translated)|\(automatic)" }
}

struct ChannelPage {
    var ref: ChannelRef
    var banner: String?
    var subscribers: String?
    var videos: [VideoItem]
    fileprivate var response: ChannelInfosResponse
    var hasMore: Bool
}

struct SearchPage {
    var videos: [VideoItem]
    var channels: [ChannelRef]
    fileprivate var token: String?
    fileprivate var visitorData: String?
    var hasMore: Bool { token != nil }

    /// This page with the next one's results after it. nil (it failed): no more.
    func adding(_ next: SearchPage?) -> SearchPage {
        var all = self
        all.videos = YouTubeService.unique(videos + (next?.videos ?? []))
        let known = Set(channels.map(\.id))
        all.channels += (next?.channels ?? []).filter { !known.contains($0.id) }
        all.token = next?.token
        return all
    }
}

/// Everything read from YouTube except the streams themselves (see StreamResolver).
/// If YouTube changes its pages, this and the YouTubeBrowse package are what needs updating.
enum YouTubeService {
    private static func model() -> YouTubeModel {
        let m = YouTubeModel()
        let region = Locale.current.region?.identifier ?? "US"
        m.selectedLocale = (I18n.shared.thai ? "th" : "en") + "-" + region
        return m
    }

    static func search(_ query: String) async throws -> SearchPage {
        let r = try await SearchResponse.sendThrowingRequest(youtubeModel: model(), data: [.query: query])
        return page(r.results, token: r.continuationToken, visitor: r.visitorData)
    }

    static func more(_ previous: SearchPage) async throws -> SearchPage {
        guard let token = previous.token else { return SearchPage(videos: [], channels: []) }
        var data: YouTubeResponse.RequestData = [.continuation: token]
        if let visitor = previous.visitorData, !visitor.isEmpty { data[.visitorData] = visitor }
        let r = try await SearchResponse.Continuation.sendThrowingRequest(youtubeModel: model(), data: data)
        return page(r.results, token: r.continuationToken, visitor: previous.visitorData)
    }

    private static func page(_ results: [any YTSearchResult], token: String?, visitor: String?) -> SearchPage {
        let channels = results.compactMap { $0 as? YTChannel }
            .map { ChannelRef(id: $0.channelId, name: $0.name ?? "", avatar: best($0.thumbnails, 240)) }
        return SearchPage(videos: videos(results), channels: channels, token: token, visitorData: visitor)
    }

    static func suggestions(_ query: String) async -> [String] {
        let r = try? await AutoCompletionResponse.sendThrowingRequest(youtubeModel: model(), data: [.query: query])
        return r?.autoCompletionEntries ?? []
    }

    static func details(_ id: String) async throws -> VideoDetails {
        let r = try await MoreVideoInfosResponse.sendThrowingRequest(youtubeModel: model(), data: [.query: id])
        var d = VideoDetails()
        d.title = r.videoTitle.flatMap { $0.isEmpty ? nil : $0 }
        d.views = r.viewsCount.fullViewsCount ?? r.viewsCount.shortViewsCount
        d.published = r.timePosted.relativePostedDate ?? r.timePosted.postedDate
        d.likes = r.likesCount.defaultState
        if let c = r.channel {
            d.channel = ChannelRef(id: c.channelId, name: c.name ?? "", avatar: best(c.thumbnails, 240))
            d.subscribers = c.subscriberCount
        }
        d.description = (r.videoDescription ?? []).compactMap(\.text).joined()
        d.chapters = (r.chapters ?? []).compactMap { c in
            guard let title = c.title, let start = c.startTimeSeconds else { return nil }
            return Chapter(title: title, start: Double(start))
        }
        d.related = videos(r.recommendedVideos).filter { $0.id != id }
        d.commentsToken = r.commentsContinuationToken
        d.commentsCount = r.commentsCount
        return d
    }

    /// The first page (the token from VideoDetails), more of them, or a comment's replies.
    static func comments(_ token: String) async throws -> (items: [CommentItem], next: String?) {
        let r = try await VideoCommentsResponse.sendThrowingRequest(youtubeModel: model(), data: [.continuation: token])
        let items = r.results.map { c in
            CommentItem(id: c.commentIdentifier, author: c.sender?.name ?? c.sender?.handle ?? "", avatar: best(c.sender?.thumbnails ?? [], 120),
                        channelId: c.sender?.channelId, text: c.text, likes: c.likesCount, published: c.timePosted,
                        replyCount: c.totalRepliesNumber, repliesToken: c.actionsParams[.repliesContinuation],
                        hearted: c.isLikedByVideoCreator ?? false)
        }
        return (items, r.continuationToken)
    }

    static func channel(_ id: String) async throws -> ChannelPage {
        let m = model()
        let info = try await ChannelInfosResponse.sendThrowingRequest(youtubeModel: m, data: [.browseId: id])
        let ref = ChannelRef(id: id, name: info.name ?? "", avatar: best(info.avatarThumbnails, 240))
        // Some channels have no Videos tab.
        let tab = info.requestParams[.videos] == nil ? info : try await info.getChannelContentThrowing(forType: .videos, youtubeModel: m)
        let items = (tab.channelContentStore[.videos] as? ChannelInfosResponse.Videos)?.items ?? []
        let token = tab.channelContentContinuationStore[.videos] ?? nil
        return ChannelPage(ref: ref, banner: best(info.bannerThumbnails, 720), subscribers: info.subscriberCount,
                           videos: own(videos(items), ref), response: tab, hasMore: token != nil)
    }

    static func more(_ page: ChannelPage) async throws -> ChannelPage {
        var page = page
        let r = try await page.response.getChannelContentContinuationThrowing(ChannelInfosResponse.Videos.self, youtubeModel: model())
        page.videos = unique(page.videos + own(videos(r.contents?.items ?? []), page.ref))
        page.response.channelContentContinuationStore[.videos] = .some(r.newContinuationToken)
        page.hasMore = r.newContinuationToken != nil
        return page
    }

    static func captionTracks(_ id: String) async throws -> [CaptionTrack] {
        let r = try await VideoInfosResponse.sendThrowingRequest(youtubeModel: model(), data: [.query: id])
        return r.captions.map {
            CaptionTrack(language: $0.languageCode, name: $0.languageName, url: $0.url, translated: $0.isTranslated, automatic: $0.isAutoGenerated)
        }
    }

    // MARK: Mapping

    static func videos(_ results: [any YTSearchResult]) -> [VideoItem] {
        unique(results.compactMap { ($0 as? YTVideo).flatMap(item) })
    }

    static func unique(_ list: [VideoItem]) -> [VideoItem] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }

    /// nil for Shorts: anything up to 60 seconds, or labelled as one.
    private static func item(_ v: YTVideo) -> VideoItem? {
        let length = v.timeLength ?? ""
        let seconds = Format.seconds(length)
        if (1...60).contains(seconds) || length.uppercased().contains("SHORTS") { return nil }
        return VideoItem(id: v.videoId, title: v.title ?? "", thumbnailURL: best(v.thumbnails, 720), channelName: v.channel?.name ?? "",
                         channelId: v.channel.flatMap { $0.channelId.isEmpty ? nil : $0.channelId },
                         channelAvatar: best(v.channel?.thumbnails ?? [], 240),
                         viewsText: v.viewCount, durationSeconds: seconds, uploadedText: v.timePosted,
                         isLive: seconds == 0 && length.lowercased() == "live")
    }

    private static func own(_ list: [VideoItem], _ ref: ChannelRef) -> [VideoItem] {
        list.map { v in
            var v = v
            v.channelId = ref.id
            if !ref.name.isEmpty { v.channelName = ref.name }
            v.channelAvatar = ref.avatar ?? v.channelAvatar
            return v
        }
    }

    /// The largest picture not taller than `height`, else whatever exists.
    private static func best(_ list: [YTThumbnail], _ height: Int) -> String? {
        let fitting = list.filter { ($0.height ?? 0) <= height }
        return (fitting.max { ($0.height ?? 0) < ($1.height ?? 0) } ?? list.first)?.url.absoluteString
    }
}
