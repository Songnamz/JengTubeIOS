import XCTest
@testable import JengTube

final class CoreTests: XCTestCase {
    func testLinks() {
        for link in ["https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=5s", "https://youtu.be/dQw4w9WgXcQ?si=x", "https://m.youtube.com/live/dQw4w9WgXcQ",
                     "jengtube://open?url=https%3A%2F%2Fyoutu.be%2FdQw4w9WgXcQ", "jengtube://watch?v=dQw4w9WgXcQ"] {
            XCTAssertEqual(YouTubeLink.videoId(in: link), "dQw4w9WgXcQ", link)
        }
        for link in ["https://example.com/watch?v=dQw4w9WgXcQ", "https://notyoutube.com/watch?v=dQw4w9WgXcQ", "hello world", "dQw4w9WgXcQ", ""] {
            XCTAssertNil(YouTubeLink.videoId(in: link), link)
        }
    }

    /// Thai Hits is ordered by these.
    func testViewCounts() {
        XCTAssertEqual(Recommendations.viewCount("1.2M views"), 1_200_000, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("345K views"), 345_000, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("1,234,567 views"), 1_234_567, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("12 views"), 12, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("2B views"), 2_000_000_000, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("การดู 1.2 ล้าน ครั้ง"), 1_200_000, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("การดู 3.5 แสน ครั้ง"), 350_000, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("การดู 4 หมื่น ครั้ง"), 40_000, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("การดู 1.1 พันล้าน ครั้ง"), 1_100_000_000, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount("No views"), 0, accuracy: 1)
        XCTAssertEqual(Recommendations.viewCount(nil), 0, accuracy: 1)
        XCTAssertEqual(Recommendations.categories.map(\.id).prefix(2), [Recommendations.forYou, Recommendations.thaiHits])
    }

    func testClock() {
        XCTAssertEqual(Format.clock(3723), "1:02:03")
        XCTAssertEqual(Format.clock(65.9), "1:05")
        XCTAssertEqual(Format.clock(.nan), "0:00")
        XCTAssertEqual(Format.seconds("1:02:03"), 3723)
        XCTAssertEqual(Format.seconds("live"), 0)
        XCTAssertEqual(Format.seconds(nil), 0)
    }

    func testHiddenWordsAndChannels() {
        var h = Hidden()
        let video = VideoItem(id: "a", title: "The FINALE explained", channelName: "Films", channelId: "UC1")
        XCTAssertTrue(h.allows(video))
        h.keywords = ["finale"]
        XCTAssertFalse(h.visible(video))
        h = Hidden(blocked: [.init(channelId: "UC1", name: "Old name")])
        XCTAssertFalse(h.visible(video))
        h = Hidden(blocked: [.init(channelId: "UC2", name: "Films")])
        XCTAssertTrue(h.visible(video), "same name, different channel")
        h = Hidden(videos: [.init(id: "a", title: "", channel: "")])
        XCTAssertTrue(h.visible(video))
        XCTAssertFalse(h.allows(video))
    }

    func testChannelFeedLeavesOutShorts() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
         <title>Chan</title><author><name>Chan</name></author>
         <entry><yt:videoId>AAAAAAAAAAA</yt:videoId><title>One &amp; two</title><link rel="alternate" href="https://www.youtube.com/watch?v=AAAAAAAAAAA"/>
          <author><name>Chan</name></author><published>2026-12-01T10:00:00+00:00</published>
          <media:group><media:title>One</media:title><media:thumbnail url="https://i.ytimg.com/vi/A/hq.jpg"/><media:community><media:statistics views="1200"/></media:community></media:group></entry>
         <entry><yt:videoId>BBBBBBBBBBB</yt:videoId><title>Short</title><link rel="alternate" href="https://www.youtube.com/shorts/BBBBBBBBBBB"/></entry>
        </feed>
        """
        let items = ChannelFeed.parse(Data(xml.utf8), channelId: "UC1")
        XCTAssertEqual(items.map(\.id), ["AAAAAAAAAAA"])
        XCTAssertEqual(items.first?.title, "One & two")
        XCTAssertEqual(items.first?.channelName, "Chan")
        XCTAssertNotNil(items.first?.publishedAt)
    }

    func testCaptions() throws {
        let json = #"{"events":[{"tStartMs":0,"dDurationMs":5000,"segs":[{"utf8":"hello "},{"utf8":"world"}]},{"tStartMs":2000,"segs":[{"utf8":"\n"}]},{"tStartMs":3000,"dDurationMs":1000,"segs":[{"utf8":"next"}]}]}"#
        let lines = try Captions.parse(Data(json.utf8))
        XCTAssertEqual(lines.map(\.text), ["hello world", "next"])
        XCTAssertEqual(Captions.line(at: 2.9, in: lines)?.text, "hello world")
        XCTAssertEqual(Captions.line(at: 3.1, in: lines)?.text, "next")
        XCTAssertNil(Captions.line(at: 9, in: lines))

        let sung = #"{"events":[{"tStartMs":0,"segs":[{"utf8":"[เพลง]"}]},{"tStartMs":1000,"segs":[{"utf8":"[Music] รักเธอ  [ปรบมือ]"}]}]}"#
        XCTAssertEqual(try Captions.parse(Data(sung.utf8)).map(\.text), ["รักเธอ"])
    }

    func testTranslatedCaptionsAreAdded() {
        let asr = CaptionTrack(language: "th", name: "ไทย", url: URL(string: "https://example.com/t?v=a&kind=asr")!, translated: false, automatic: true)
        let all = YouTubeService.withTranslations([asr])
        XCTAssertEqual(all.map(\.language), ["th", "en"])
        XCTAssertEqual(all.last?.url.absoluteString, "https://example.com/t?v=a&kind=asr&tlang=en")
        XCTAssertTrue(all.last?.translated == true)
        XCTAssertEqual(YouTubeService.withTranslations([]).count, 0)
    }

    func testCaptionTrackPrefersTheVideosOwn() {
        let url = URL(string: "https://example.com")!
        func track(_ l: String, _ translated: Bool, _ automatic: Bool) -> CaptionTrack { .init(language: l, name: l, url: url, translated: translated, automatic: automatic) }
        let tracks = [track("en", false, true), track("en-GB", false, false), track("th", true, false)]
        XCTAssertEqual(Captions.track("en", in: tracks)?.language, "en-GB")
        XCTAssertEqual(Captions.track("th", in: tracks)?.translated, true)
        XCTAssertNil(Captions.track("", in: tracks))
    }

    func testSponsorSegments() throws {
        let json = #"[{"videoID":"other","segments":[]},{"videoID":"abc","segments":[{"category":"intro","segment":[30,40],"UUID":"2"},{"category":"sponsor","segment":[5.5,20],"UUID":"1"},{"category":"outro","segment":[9,9],"UUID":"3"}]}]"#
        XCTAssertEqual(try SponsorBlock.parse(Data(json.utf8), videoId: "abc").map(\.id), ["1", "2"])
    }

    func testAndroidBackup() throws {
        let json = #"""
        {"app":"JengTube","format":1,"settings":{"defaultQuality":"1080p"},
         "watchHistory":[{"videoId":"AAAAAAAAAAA","title":"T","channelName":"C","durationSeconds":100,"positionMs":50000,"watchedAt":1765000000000,"account":""}],
         "searchHistory":[{"query":"q","searchedAt":1765000000000}],
         "webPlayerVideos":[{"videoId":"BBBBBBBBBBB","addedAt":1765000000000}],
         "hidden":{"videos":[],"notRecommended":[],"blocked":[{"id":"UC1","name":"B"}],"keywords":["spoiler"]},
         "channelGroups":[{"id":"g","name":"Tech","channels":[{"id":"UC2","name":"N"}]}],
         "watchTime":{"2026-12-01":{"s":120,"c":{"C":120}}}}
        """#
        let c = try Backup.parse(Data(json.utf8))
        XCTAssertEqual(c.history.first?.position, 50)
        XCTAssertEqual(c.history.first?.fraction, 0.5)
        XCTAssertEqual(c.searches.first?.query, "q")
        XCTAssertEqual(c.hidden.blocked.first?.channelId, "UC1")
        XCTAssertEqual(c.groups.first?.channels.first?.id, "UC2")
        XCTAssertEqual(c.watchTime["2026-12-01"]?.c["C"], 120)
        XCTAssertNotNil(c.web["BBBBBBBBBBB"])
        XCTAssertThrowsError(try Backup.parse(Data("{}".utf8)))
    }

    @MainActor
    func testExportCanBeReadBack() throws {
        XCTAssertNoThrow(try Backup.parse(try Backup.export()))
    }

    func testTakeout() {
        let id = "UC" + String(repeating: "a", count: 22)
        let csv = "Channel Id,Channel Url,Channel Title\r\n\(id),http://www.youtube.com/channel/\(id),\"A, \"\"B\"\"\"\r\n"
        XCTAssertEqual(Channels.parseTakeout(csv), [ChannelRef(id: id, name: "A, \"B\"", avatar: nil)])
    }

    func testFileNameIsSafe() {
        let name = Downloads.fileName(VideoItem(id: "AAAAAAAAAAA", title: "../a/b: c?"), "mp4")
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.hasPrefix("."))
        XCTAssertTrue(name.hasSuffix("[AAAAAAAAAAA].mp4"))
    }

    func testThaiStringsKeepTheirPlaceholders() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "th", withExtension: "json"))
        let table = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
        XCTAssertFalse(table.isEmpty)
        for (en, th) in table {
            XCTAssertEqual(en.components(separatedBy: "%@").count, th.components(separatedBy: "%@").count, en)
        }
    }

    func testWebPlayerResources() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "webplayer", withExtension: "js"))
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("__CSS_JSON__"))
        XCTAssertNotNil(Bundle.main.url(forResource: "webplayer", withExtension: "css"))
    }
}
