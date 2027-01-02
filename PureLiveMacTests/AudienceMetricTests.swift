import XCTest
@testable import PureLiveMac

final class AudienceMetricTests: XCTestCase {
    func testWatchingFormatRejectsCumulativeAndZeroAndFormatsExactValues() {
        XCTAssertEqual(WatchingFormat.text(""), "")
        XCTAssertEqual(WatchingFormat.text("   "), "")
        XCTAssertEqual(WatchingFormat.text("3.4万人看过"), "")
        XCTAssertEqual(WatchingFormat.text("123人看过"), "")
        XCTAssertEqual(WatchingFormat.text("0"), "")
        XCTAssertEqual(WatchingFormat.text("-10"), "")
        XCTAssertEqual(WatchingFormat.text("abc"), "")
        XCTAssertEqual(WatchingFormat.text("万+"), "")

        XCTAssertEqual(WatchingFormat.text("342"), "342")
        XCTAssertEqual(WatchingFormat.text("9999"), "9999")
        XCTAssertEqual(WatchingFormat.text("19342"), "1.9万")
        XCTAssertEqual(WatchingFormat.text("20486"), "2.0万")
        XCTAssertEqual(WatchingFormat.text("1234567"), "123万")
        XCTAssertEqual(WatchingFormat.text("12,345"), "1.2万")
        XCTAssertEqual(WatchingFormat.text("1.5万人在看"), "1.5万")
        XCTAssertEqual(WatchingFormat.text("1万+"), "1万+")
    }

    func testWatchingFormatExactIntegerGroupingLabelAndTooltip() {
        XCTAssertEqual(WatchingFormat.exactInteger("20486"), 20486)
        XCTAssertEqual(WatchingFormat.exactInteger("12,345"), 12345)
        XCTAssertNil(WatchingFormat.exactInteger("0"))
        XCTAssertNil(WatchingFormat.exactInteger("1.9万"))
        XCTAssertNil(WatchingFormat.exactInteger("3.4万人看过"))

        XCTAssertEqual(WatchingFormat.groupedInteger(342), "342")
        XCTAssertEqual(WatchingFormat.groupedInteger(9999), "9,999")
        XCTAssertEqual(WatchingFormat.groupedInteger(20486), "20,486")
        XCTAssertEqual(WatchingFormat.groupedInteger(1_234_567), "1,234,567")

        XCTAssertEqual(WatchingFormat.playerLabel(raw: "20486", metric: .online), "2.0万 在线")
        XCTAssertEqual(WatchingFormat.playerLabel(raw: "345000", metric: .popularity), "34.5万 热度")
        XCTAssertEqual(WatchingFormat.playerLabel(raw: "3.4万人看过", metric: .online), "")
        XCTAssertEqual(WatchingFormat.playerLabel(raw: "0", metric: .popularity), "")

        XCTAssertEqual(WatchingFormat.tooltip(raw: "20486", metric: .online), "实时在线观众：20,486")
        XCTAssertEqual(WatchingFormat.tooltip(raw: "345000", metric: .popularity), "平台人气/热度：345,000")
        XCTAssertEqual(WatchingFormat.tooltip(raw: "1万+", metric: .online), "实时在线观众：1万+")
        XCTAssertEqual(WatchingFormat.tooltip(raw: "0", metric: .online), "")
    }

    func testDouyinExtractOnlineViewersIgnoresCumulativeAndSkipsZeroPlaceholders() {
        let cumulativeOnly: [String: Any] = [
            "room_view_stats": [
                "display_long": "3.4万人看过",
                "display_value": 34210,
            ],
            "stats": [
                "total_user": 50000,
                "total_user_str": "5万",
            ],
            "total_user": 99999,
            "total_user_str": "9.9万",
        ]
        XCTAssertEqual(DouyinSite.extractOnlineViewers(from: cumulativeOnly), "")

        let withTopLevelConcurrent: [String: Any] = [
            "user_count": 318,
            "user_count_str": "318",
            "room_view_stats": [
                "display_long": "3.4万人看过",
                "display_value": 34210,
            ],
            "stats": [
                "user_count_str": "58",
                "total_user_str": "3131",
            ],
        ]
        XCTAssertEqual(DouyinSite.extractOnlineViewers(from: withTopLevelConcurrent), "318")

        let withZeroTopLevel: [String: Any] = [
            "user_count": 0,
            "user_count_str": "0",
            "room_view_stats": [
                "display_long": "2.1万人看过",
                "display_value": 21000,
            ],
            "stats": [
                "user_count_str": "58",
                "total_user_str": "3131",
            ],
        ]
        XCTAssertEqual(DouyinSite.extractOnlineViewers(from: withZeroTopLevel), "58")

        let withNestedViewStatsOnline: [String: Any] = [
            "user_count": NSNull(),
            "room_view_stats": [
                "display_long": "1.2万人看过",
                "online_user_count": 765,
            ],
        ]
        XCTAssertEqual(DouyinSite.extractOnlineViewers(from: withNestedViewStatsOnline), "765")

        let withBooleanPlaceholder: [String: Any] = [
            "user_count": true,
            "online_user_for_anchor": 42,
        ]
        XCTAssertEqual(DouyinSite.extractOnlineViewers(from: withBooleanPlaceholder), "42")
    }

    func testDouyinExtractOnlineViewersFromHTMLSegment() {
        let htmlWithNumeric = #""user_count_str":"88","user_count":1234,"display_long":"3.4万人看过""#
        XCTAssertEqual(DouyinSite.extractOnlineViewers(fromHTMLSegment: htmlWithNumeric), "1234")

        let htmlWithZeroNumeric = #""user_count":0,"user_count_str":"88""#
        XCTAssertEqual(DouyinSite.extractOnlineViewers(fromHTMLSegment: htmlWithZeroNumeric), "88")

        let htmlWithCumulativeOnly = #""user_count_str":"3.4万人看过","display_value":34000"#
        XCTAssertEqual(DouyinSite.extractOnlineViewers(fromHTMLSegment: htmlWithCumulativeOnly), "")
    }

    func testBilibiliStrictNonNegativeIntAndRankParsers() {
        XCTAssertEqual(BilibiliSite.strictNonNegativeInt(20486), 20486)
        XCTAssertEqual(BilibiliSite.strictNonNegativeInt(0), 0)
        XCTAssertEqual(BilibiliSite.strictNonNegativeInt("342"), 342)
        XCTAssertNil(BilibiliSite.strictNonNegativeInt(-1))
        XCTAssertNil(BilibiliSite.strictNonNegativeInt(12.5))
        XCTAssertNil(BilibiliSite.strictNonNegativeInt(true))
        XCTAssertNil(BilibiliSite.strictNonNegativeInt(false))
        XCTAssertNil(BilibiliSite.strictNonNegativeInt(NSNull()))
        XCTAssertNil(BilibiliSite.strictNonNegativeInt(nil))
        XCTAssertNil(BilibiliSite.strictNonNegativeInt("12.5"))
        XCTAssertNil(BilibiliSite.strictNonNegativeInt(""))

        // Preserves exact integer > 9999.
        XCTAssertEqual(
            BilibiliSite.parseOnlineGoldRankResponse(["code": 0, "data": ["onlineNum": 20486]]),
            .updated(AudienceSnapshot(text: "20486", metric: .online))
        )
        XCTAssertEqual(
            BilibiliSite.parseOnlineGoldRankResponse(["code": 0, "data": ["onlineNum": "342"]]),
            .updated(AudienceSnapshot(text: "342", metric: .online))
        )
        XCTAssertEqual(
            BilibiliSite.parseOnlineGoldRankResponse(["code": 0, "data": ["onlineNum": 0]]),
            .updated(AudienceSnapshot(text: "0", metric: .online))
        )
        XCTAssertEqual(
            BilibiliSite.parseOnlineGoldRankResponse(["code": 0, "data": ["onlineNum": -1]]),
            .transientFailure
        )
        XCTAssertEqual(
            BilibiliSite.parseOnlineGoldRankResponse(["code": 0, "data": ["onlineNum": 12.5]]),
            .transientFailure
        )
        XCTAssertEqual(
            BilibiliSite.parseOnlineGoldRankResponse(["code": 0, "data": ["onlineNum": true]]),
            .transientFailure
        )
        XCTAssertEqual(
            BilibiliSite.parseOnlineGoldRankResponse(["code": 0, "data": [String: Any]()]),
            .transientFailure
        )

        for code in [-352, -412, 412, 429] {
            XCTAssertEqual(
                BilibiliSite.parseOnlineGoldRankResponse(["code": code, "message": "blocked"]),
                .rateLimited
            )
            XCTAssertEqual(
                BilibiliSite.parseContributionRankResponse(["code": code, "message": "blocked"]),
                .rateLimited
            )
        }

        // Prefers exact integer count over coarse count_text.
        XCTAssertEqual(
            BilibiliSite.parseContributionRankResponse([
                "code": 0,
                "data": ["count": 19342, "count_text": "1万+"],
            ]),
            .updated(AudienceSnapshot(text: "19342", metric: .online))
        )
        XCTAssertEqual(
            BilibiliSite.parseContributionRankResponse([
                "code": 0,
                "data": ["count_text": "1万+"],
            ]),
            .updated(AudienceSnapshot(text: "1万+", metric: .online))
        )
    }

    func testLiveRoomLegacyDecodingAndMetricMerge() throws {
        let cases: [(String, AudienceMetricKind)] = [
            ("douyin", .online),
            ("bilibili", .popularity),
            ("douyu", .popularity),
            ("huya", .popularity),
        ]
        for (platformRaw, expectedMetric) in cases {
            let json = """
            {
                "platform": "\(platformRaw)",
                "roomId": "1001",
                "title": "标题",
                "nick": "主播",
                "cover": "",
                "avatar": "",
                "watching": "500",
                "area": "游戏",
                "status": "live"
            }
            """
            let decoded = try JSONDecoder().decode(LiveRoom.self, from: Data(json.utf8))
            XCTAssertEqual(decoded.audienceMetric, expectedMetric)
        }

        let discoverRoom = LiveRoom(
            platform: .bilibili,
            roomId: "7777",
            title: "B站直播",
            nick: "UP",
            cover: "",
            avatar: "",
            watching: "345000",
            area: "网游",
            status: .live
        )
        XCTAssertEqual(discoverRoom.audienceMetric, .popularity)

        let onlineDetail = LiveRoom(
            platform: .bilibili,
            roomId: "7777",
            title: "B站直播",
            nick: "UP",
            cover: "",
            avatar: "",
            watching: "19342",
            area: "网游",
            status: .live,
            audienceMetric: .online
        )
        let upgraded = discoverRoom.merged(with: onlineDetail)
        XCTAssertEqual(upgraded.watching, "19342")
        XCTAssertEqual(upgraded.audienceMetric, .online)

        let emptyWatchingLive = LiveRoom(
            platform: .bilibili,
            roomId: "7777",
            title: "B站直播新标题",
            nick: "UP",
            cover: "",
            avatar: "",
            watching: "",
            area: "网游",
            status: .live,
            audienceMetric: .popularity
        )
        let preserved = upgraded.merged(with: emptyWatchingLive)
        XCTAssertEqual(preserved.watching, "19342")
        XCTAssertEqual(preserved.audienceMetric, .online)

        let offline = LiveRoom(
            platform: .bilibili,
            roomId: "7777",
            title: "B站直播",
            nick: "UP",
            cover: "",
            avatar: "",
            watching: "999",
            area: "网游",
            status: .offline,
            audienceMetric: .online
        )
        let cleared = upgraded.merged(with: offline)
        XCTAssertEqual(cleared.watching, "")
    }

    @MainActor
    func testLibraryStoreSanitizesLegacyCumulativeWatchingOnLoad() throws {
        let suiteName = "purelive.audience.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyJSON = """
        [{
            "platform": "douyin",
            "roomId": "999",
            "title": "抖音直播",
            "nick": "主播",
            "cover": "",
            "avatar": "",
            "watching": "3.4万人看过",
            "area": "",
            "status": "live"
        }]
        """
        defaults.set(Data(legacyJSON.utf8), forKey: "purelive.favorites")

        let store = LibraryStore(defaults: defaults)
        XCTAssertEqual(store.favorites.count, 1)
        XCTAssertEqual(store.favorites[0].watching, "")
        XCTAssertEqual(store.favorites[0].audienceMetric, .online)
    }
}
