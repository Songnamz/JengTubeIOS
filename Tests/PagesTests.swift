import XCTest
@testable import JengTube

/// Samples cut down from what YouTube sends; nothing here contacts it.
final class PagesTests: XCTestCase {
    private func node(_ json: String) throws -> Node { try Node(data: Data(json.utf8)) }

    /// `rows`: the lines under the title, each a list of texts. `channel` makes the first one a link.
    private func lockup(_ id: String, _ rows: [[String]], badge: String = "10:00", style: String = "THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT", channel: String? = nil) -> String {
        let lines = rows.enumerated().map { i, row -> String in
            let parts = row.map { text -> String in
                var link = ""
                if i == 0, let channel { link = #","commandRuns":[{"onTap":{"innertubeCommand":{"browseEndpoint":{"browseId":"\#(channel)"}}}}]"# }
                return #"{"text":{"content":"\#(text)"\#(link)}}"#
            }
            return #"{"metadataParts":[\#(parts.joined(separator: ","))]}"#
        }
        let image = #"{"thumbnailViewModel":{"image":{"sources":[{"url":"https://i.ytimg.com/a.jpg","height":202}]},"overlays":[{"thumbnailBottomOverlayViewModel":{"badges":[{"thumbnailBadgeViewModel":{"text":"\#(badge)","badgeStyle":"\#(style)"}}]}}]}}"#
        let meta = #"{"lockupMetadataViewModel":{"title":{"content":"Title"},"metadata":{"contentMetadataViewModel":{"metadataRows":[\#(lines.joined(separator: ","))]}}}}"#
        return #"{"lockupViewModel":{"contentId":"\#(id)","contentType":"LOCKUP_CONTENT_TYPE_VIDEO","contentImage":\#(image),"metadata":\#(meta)}}"#
    }

    private func token(_ t: String) -> String {
        #"{"continuationItemViewModel":{"continuationCommand":{"innertubeCommand":{"continuationCommand":{"token":"\#(t)"}}}}}"#
    }

    func testVideoWithChannelName() throws {
        let item = PageReader.item(try node(lockup("AAAAAAAAAAA", [["Someone"], ["4M views", "4 years ago"]], channel: "UC1")))?.video
        XCTAssertEqual(item?.channelName, "Someone")
        XCTAssertEqual(item?.channelId, "UC1")
        XCTAssertEqual(item?.viewsText, "4M views")
        XCTAssertEqual(item?.uploadedText, "4 years ago")
        XCTAssertEqual(item?.durationSeconds, 600)
    }

    func testVideoOnItsOwnChannelsPage() throws {
        let item = PageReader.item(try node(lockup("AAAAAAAAAAA", [["4M views", "4 years ago"]])))?.video
        XCTAssertEqual(item?.channelName, "")
        XCTAssertEqual(item?.viewsText, "4M views")
        XCTAssertEqual(item?.uploadedText, "4 years ago")
    }

    func testShortAndLive() throws {
        XCTAssertNotNil(PageReader.item(try node(lockup("AAAAAAAAAAA", [["1 view"]], badge: "0:30")))?.short)
        let live = lockup("AAAAAAAAAAA", [["80 watching"]], badge: "LIVE", style: "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE")
        XCTAssertEqual(PageReader.item(try node(live))?.video?.isLive, true)
    }

    func testPlaylistTakesTheTokenNextToItsVideos() throws {
        let video = lockup("AAAAAAAAAAA", [["Someone"], ["1 view"]], channel: "UC1")
        let page = #"{"header":{"pageHeaderRenderer":{"pageTitle":"List"}},"contents":{"sectionListRenderer":{"contents":[{"itemSectionRenderer":{"contents":[\#(video),MORE]}},\#(token("suggestions"))]}}}"#
        let long = YouTubeService.readPlaylist(try node(page.replacingOccurrences(of: "MORE", with: token("rest"))), id: "PL1")
        XCTAssertEqual(long.title, "List")
        XCTAssertEqual(long.videos.map(\.id), ["AAAAAAAAAAA"])
        XCTAssertEqual(long.more, .token("rest"))
        let short = YouTubeService.readPlaylist(try node(page.replacingOccurrences(of: ",MORE", with: "")), id: "PL1")
        XCTAssertNil(short.more)
    }

    func testMixContinuesFromItsLastVideo() throws {
        func video(_ id: String) -> String { #"{"playlistPanelVideoRenderer":{"videoId":"\#(id)","title":{"simpleText":"T"},"lengthText":{"simpleText":"3:34"},"longBylineText":{"runs":[{"text":"C"}]}}}"# }
        let json = #"{"contents":{"twoColumnWatchNextResults":{"playlist":{"playlist":{"title":"Mix - T","contents":[\#(video("AAAAAAAAAAA")),\#(video("BBBBBBBBBBB"))]}}}}}"#
        let page = YouTubeService.readMix(try node(json), id: "RDAAAAAAAAAAA", offset: 25)
        XCTAssertEqual(page.videos.map(\.durationSeconds), [214, 214])
        XCTAssertEqual(page.more, .mix(id: "RDAAAAAAAAAAA", after: "BBBBBBBBBBB", index: 27))
    }

    func testMixSeeds() {
        XCTAssertEqual(PlaylistRef.seed("RDdQw4w9WgXcQ"), "dQw4w9WgXcQ")
        XCTAssertEqual(PlaylistRef.seed("RDAMVMdQw4w9WgXcQ"), "dQw4w9WgXcQ")
        XCTAssertNil(PlaylistRef.seed("PLdQw4w9WgXcQ"))
        XCTAssertTrue(PlaylistRef.isMix("RDdQw4w9WgXcQ"))
        XCTAssertFalse(PlaylistRef.isMix("RDCLAK5uy_abc"))
    }

    func testSearchFilters() {
        XCTAssertNil(SearchFilters().parameter)
        XCTAssertEqual(SearchFilters(kind: .playlists).parameter, "EgIQA_ABAQ==")
        XCTAssertEqual(SearchFilters(length: .under4, sort: .views).parameter, "CAMSAhgB8AEB")
        XCTAssertEqual(SearchFilters(kind: .channels, length: .over20).parameter, SearchFilters(kind: .channels).parameter)
    }

    func testChannelTabs() throws {
        func tab(_ path: String) -> String {
            #"{"tabRenderer":{"title":"x","endpoint":{"commandMetadata":{"webCommandMetadata":{"url":"/@c/\#(path)"}},"browseEndpoint":{"params":"p-\#(path)"}}}}"#
        }
        let json = #"{"metadata":{"channelMetadataRenderer":{"title":"C"}},"contents":{"twoColumnBrowseResultsRenderer":{"tabs":[\#(["store", "posts", "streams", "videos", "featured"].map(tab).joined(separator: ","))]}}}"#
        let page = YouTubeService.readChannel(try node(json), id: "UC1")
        XCTAssertEqual(page.ref.name, "C")
        XCTAssertEqual(page.tabs.map(\.kind), [.home, .videos, .live, .posts])
    }

    func testPosts() throws {
        let json = #"{"onResponseReceivedEndpoints":[{"appendContinuationItemsAction":{"continuationItems":[{"backstagePostThreadRenderer":{"post":{"backstagePostRenderer":{"postId":"1","authorText":{"runs":[{"text":"C"}]},"contentText":{"runs":[{"text":"Hi "},{"text":"there"}]},"voteCount":{"simpleText":"5"},"backstageAttachment":{"backstageImageRenderer":{"image":{"thumbnails":[{"url":"//yt3.ggpht.com/a","height":288}]}}}}}}},{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"next"}}}}]}}]}"#
        let content = YouTubeService.readTab(try node(json), .posts, of: ChannelRef(id: "UC1", name: "C"))
        XCTAssertEqual(content.posts.first?.text, "Hi there")
        XCTAssertEqual(content.posts.first?.images, ["https://yt3.ggpht.com/a"])
        XCTAssertEqual(content.next, "next")
    }

    func testLiveChat() throws {
        let json = #"{"continuationContents":{"liveChatContinuation":{"continuations":[{"invalidationContinuationData":{"continuation":"n"}}],"actions":[{"addChatItemAction":{"item":{"liveChatTextMessageRenderer":{"id":"1","authorName":{"simpleText":"@a"},"message":{"runs":[{"text":"hi "},{"emoji":{"emojiId":"😀"}}]},"authorBadges":[{"liveChatAuthorBadgeRenderer":{"icon":{"iconType":"OWNER"}}}]}}}},{"removeChatItemAction":{}}]}}}"#
        let chat = YouTubeService.readChat(try node(json))
        XCTAssertEqual(chat.messages.map(\.text), ["hi 😀"])
        XCTAssertEqual(chat.messages.first?.byOwner, true)
        XCTAssertEqual(chat.next, "n")
    }

    func testLinks() {
        XCTAssertEqual(YouTubeLink.of("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL1"), .video("dQw4w9WgXcQ", playlist: "PL1"))
        XCTAssertEqual(YouTubeLink.of("https://youtu.be/dQw4w9WgXcQ"), .video("dQw4w9WgXcQ", playlist: nil))
        XCTAssertEqual(YouTubeLink.of("https://www.youtube.com/playlist?list=PL1"), .playlist("PL1"))
        XCTAssertEqual(YouTubeLink.of("https://m.youtube.com/@name/videos"), .channel("https://www.youtube.com/@name"))
        XCTAssertEqual(YouTubeLink.of("jengtube://open?url=https%3A%2F%2Fwww.youtube.com%2Fchannel%2FUC1"), .channel("https://www.youtube.com/channel/UC1"))
        XCTAssertNil(YouTubeLink.of("https://www.youtube.com/"))
        XCTAssertNil(YouTubeLink.of("cats"))
    }

    // MARK: The playlist being played

    private func videos(_ ids: String...) -> [VideoItem] { ids.map { VideoItem(id: $0, title: $0) } }

    func testPlaylistMovesAndLoops() throws {
        var list = try XCTUnwrap(PlayingPlaylist(id: "PL", title: "", videos: videos("a", "b", "c"), start: "b"))
        XCTAssertEqual(list.previous?.id, "a")
        XCTAssertEqual(list.next?.id, "c")
        list.move(to: "elsewhere")
        XCTAssertEqual(list.current?.id, "b")
        list.move(to: "c")
        XCTAssertNil(list.next)
        list.loop = true
        XCTAssertEqual(list.next?.id, "a")
        XCTAssertNil(PlayingPlaylist(id: "PL", title: "", videos: []))
    }

    func testShuffleKeepsTheCurrentVideo() throws {
        var list = try XCTUnwrap(PlayingPlaylist(id: "PL", title: "", videos: videos("a", "b", "c", "d"), start: "c"))
        list.setShuffle(true)
        XCTAssertEqual(list.items.first?.id, "c")
        XCTAssertEqual(Set(list.items.map(\.id)), ["a", "b", "c", "d"])
        list.setShuffle(false)
        XCTAssertEqual(list.items.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(list.current?.id, "c")
    }

    func testPlaylistArrivesAndGrows() throws {
        var list = try XCTUnwrap(PlayingPlaylist(id: "RDb", title: "Mix", videos: videos("b"), loading: true))
        list.load(PlaylistPage(id: "RDb", title: "Mix - b", videos: videos("a", "b"), more: .token("1")))
        XCTAssertFalse(list.loading)
        XCTAssertEqual(list.current?.id, "b")
        XCTAssertTrue(list.runningOut)
        list.extend(videos("b", "c"), more: .token("2"))
        XCTAssertEqual(list.items.map(\.id), ["a", "b", "c"])
        list.extend(videos("c"), more: .token("3"))
        XCTAssertNil(list.more)
    }

    // MARK: Updates

    func testUpdates() throws {
        let json = #"{"apps":[{"versions":[{"version":"0.1.12","localizedDescription":"New","downloadURL":"https://github.com/a/b/JengTube-0.1.12.ipa","size":5}]}]}"#
        let release = try XCTUnwrap(Updater.parse(Data(json.utf8)))
        XCTAssertEqual(release.version, "0.1.12")
        func link(_ i: Updater.Installer) -> String? { i.url(for: release.ipa)?.absoluteString }
        XCTAssertEqual(link(.kSign), "ksign://install/https://github.com/a/b/JengTube-0.1.12.ipa")
        XCTAssertEqual(link(.trollStore), "apple-magnifier://install?url=https%3A%2F%2Fgithub.com%2Fa%2Fb%2FJengTube-0.1.12.ipa")
        XCTAssertNil(Updater.parse(Data("{}".utf8)))
        XCTAssertTrue(Updater.isNewer("0.1.12", than: "0.1.9"))
        XCTAssertFalse(Updater.isNewer("0.1.9", than: "0.1.9"))
    }

    // MARK: New videos

    func testNewUploads() {
        let now = Date()
        func video(_ id: String, _ channel: String, daysAgo: Double) -> VideoItem {
            VideoItem(id: id, title: "", channelId: channel, publishedAt: now.addingTimeInterval(-daysAgo * 86_400))
        }
        let found = Uploads.fresh([video("new", "UC1", daysAgo: 1), video("old", "UC1", daysAgo: 5), video("have", "UC1", daysAgo: 1), video("first", "UC2", daysAgo: 1)],
                                  have: ["have"], known: ["UC1"], now: now)
        XCTAssertEqual(found.map(\.id), ["new", "first"])
        XCTAssertEqual(found.map(\.read), [false, true])
    }
}
