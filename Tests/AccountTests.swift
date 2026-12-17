import XCTest
@testable import JengTube

/// Nothing here contacts Google.
final class AccountTests: XCTestCase {
    private func node(_ json: String) throws -> Node { try Node(data: Data(json.utf8)) }

    func testSignInPage() {
        // The example in the PKCE standard (RFC 7636).
        XCTAssertEqual(SignIn.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertTrue(SignIn.scheme.hasPrefix("com.googleusercontent.apps.364105908876-"))
        let page = SignIn.page(verifier: "my-verifier", state: "s").absoluteString
        XCTAssertTrue(page.contains("code_challenge_method=S256"))
        XCTAssertFalse(page.contains("my-verifier"))
    }

    func testOnlyOurOwnAnswerCounts() throws {
        let good = try XCTUnwrap(URL(string: "com.x:/oauth2redirect?state=s&code=4%2Fabc"))
        XCTAssertEqual(try SignIn.code(in: good, state: "s"), "4/abc")
        XCTAssertThrowsError(try SignIn.code(in: good, state: "other"))
        let denied = try XCTUnwrap(URL(string: "com.x:/oauth2redirect?error=access_denied&state=s"))
        XCTAssertThrowsError(try SignIn.code(in: denied, state: "s")) { error in
            guard case SignIn.Problem.cancelled = error else { return XCTFail("\(error)") }
        }
    }

    func testDurations() {
        XCTAssertEqual(DataAPI.seconds("PT1H2M3S"), 3723)
        XCTAssertEqual(DataAPI.seconds("P1DT1M"), 86_460)
        XCTAssertEqual(DataAPI.seconds("PT45S"), 45)
        XCTAssertEqual(DataAPI.seconds("P0D"), 0)
    }

    func testReadsTheAPI() throws {
        let video = DataAPI.video(try node(#"{"id":"AAAAAAAAAAA","snippet":{"title":"T","channelTitle":"C","channelId":"UC1","publishedAt":"2024-01-02T03:04:05Z","liveBroadcastContent":"none","thumbnails":{"default":{"url":"small"},"high":{"url":"big"}}},"contentDetails":{"duration":"PT3M34S"},"statistics":{"viewCount":"1200"}}"#))
        XCTAssertEqual(video?.durationSeconds, 214)
        XCTAssertEqual(video?.thumbnailURL, "big")
        XCTAssertEqual(video?.channelId, "UC1")
        XCTAssertNotNil(video?.publishedAt)
        XCTAssertEqual(video?.isLive, false)

        let subscription = DataAPI.subscription(try node(#"{"id":"sub","snippet":{"title":"C","resourceId":{"channelId":"UC1"}}}"#))
        XCTAssertEqual(subscription, Subscription(id: "sub", channel: ChannelRef(id: "UC1", name: "C")))
        XCTAssertNil(DataAPI.subscription(try node("{}")))

        let playlist = DataAPI.playlist(try node(#"{"id":"PL1","snippet":{"title":"P"},"contentDetails":{"itemCount":3}}"#))
        XCTAssertEqual(playlist?.mine, true)
        XCTAssertEqual(playlist?.title, "P")
    }

    func testFailures() {
        let quota = DataAPI.failure(403, Data(#"{"error":{"message":"m","errors":[{"reason":"quotaExceeded"}]}}"#.utf8))
        XCTAssertEqual(quota.reason, "quotaExceeded")
        XCTAssertEqual(DataAPI.failure(500, Data()).status, 500)
    }
}
