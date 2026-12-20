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

/// YouTube's small pictures of a video, for dragging the seek bar.
struct Storyboard {
    fileprivate let board: YTStoryboard

    /// The sheet that holds the picture at `time`, and where in it.
    func frame(at time: Double, duration: Double) -> (sheet: URL, area: CGRect)? {
        guard let t = board.tile(at: time, duration: duration, maximumWidth: 320, maximumHeight: 180) else { return nil }
        return (sheet: t.url, area: CGRect(x: t.column * t.level.width, y: t.row * t.level.height, width: t.level.width, height: t.level.height))
    }
}

/// Everything read from YouTube except the streams themselves (see StreamResolver).
/// If YouTube changes its pages, this and the YouTubeBrowse package are what needs updating.
enum YouTubeService {
    private static func model() -> YouTubeModel {
        let m = YouTubeModel()
        let region = Locale.current.regionId ?? "US"
        m.selectedLocale = (I18n.shared.thai ? "th" : "en") + "-" + region
        return m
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

    static func playerExtras(_ id: String) async throws -> (captions: [CaptionTrack], storyboard: Storyboard?) {
        // Caption addresses from the web page carry "exp=xpe": without a proof-of-origin token YouTube
        // answers them with an empty file. The iOS app's addresses work as they are.
        async let app = appPlayer(id)
        async let web = webPlayer(id)
        let fromApp = await app, fromWeb = await web
        guard fromApp != nil || fromWeb != nil else {
            // Both failed: ask once more for the error to show.
            let r = try await VideoInfosResponse.sendThrowingRequest(youtubeModel: model(), data: [.query: id])
            return (captions: [], storyboard: r.storyboard.map { Storyboard(board: $0) })
        }
        let appTracks = fromApp?.captions ?? []
        let source = appTracks.isEmpty ? (fromWeb?.captions ?? []).filter { !$0.url.absoluteString.contains("exp=xpe") } : appTracks
        let tracks = withTranslations(source.map {
            CaptionTrack(language: $0.languageCode, name: $0.languageName, url: $0.url, translated: $0.isTranslated, automatic: $0.isAutoGenerated)
        })
        let board = fromWeb?.storyboard ?? fromApp?.storyboard
        return (captions: tracks, storyboard: board.map { Storyboard(board: $0) })
    }

    /// The iOS app's list often has no translations: add English and Thai, translated by YouTube from
    /// the video's own captions (else its automatic ones).
    static func withTranslations(_ tracks: [CaptionTrack]) -> [CaptionTrack] {
        let own = tracks.filter { !$0.translated }
        guard let source = own.first(where: { !$0.automatic }) ?? own.first else { return tracks }
        var all = tracks
        for (code, name) in [("en", "English"), ("th", "ไทย")] where !all.contains(where: { $0.language == code || $0.language.hasPrefix(code + "-") }) {
            guard var comps = URLComponents(url: source.url, resolvingAgainstBaseURL: false) else { continue }
            comps.queryItems = (comps.queryItems ?? []).filter { $0.name != "tlang" } + [URLQueryItem(name: "tlang", value: code)]
            guard let url = comps.url else { continue }
            all.append(CaptionTrack(language: code, name: name, url: url, translated: true, automatic: source.automatic))
        }
        return all
    }

    /// The channel that posted a video, from its player page: for when the details don't load.
    static func owner(_ id: String) async -> ChannelRef? {
        var c = await webPlayer(id)?.channel
        if c == nil { c = await appPlayer(id)?.channel }
        guard let c else { return nil }
        return ChannelRef(id: c.channelId, name: c.name ?? "", avatar: nil)
    }

    private static func appPlayer(_ id: String) async -> VideoInfosResponse? {
        try? await VideoInfosWithDownloadFormatsResponse.sendThrowingRequest(youtubeModel: model(), data: [.query: id]).videoInfos
    }

    private static func webPlayer(_ id: String) async -> VideoInfosResponse? {
        try? await VideoInfosResponse.sendThrowingRequest(youtubeModel: model(), data: [.query: id])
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

    /// The largest picture not taller than `height`, else whatever exists.
    private static func best(_ list: [YTThumbnail], _ height: Int) -> String? {
        let fitting = list.filter { ($0.height ?? 0) <= height }
        return (fitting.max { ($0.height ?? 0) < ($1.height ?? 0) } ?? list.first)?.url.absoluteString
    }
}
