import XCTest
@testable import PureLiveMac

final class SiteResolveTests: XCTestCase {
    func testBilibiliHighestQualityResolvesPlayableLine() async throws {
        let site = BilibiliSite()
        let rooms = try await site.recommend(page: 1)
        let room = try XCTUnwrap(rooms.first)
        let qualities = try await site.qualities(for: room)
        let best = try XCTUnwrap(SiteRegistry.highestQuality(in: qualities))
        XCTAssertEqual(best.sort, qualities.map(\.sort).max())
        let resolution = try await site.resolve(room: room, quality: best)
        XCTAssertFalse(resolution.lines.isEmpty)
        XCTAssertFalse(resolution.appliedQualityName.isEmpty)
    }

    func testDouyuHighestQualityResolvesPlayableLine() async throws {
        let site = DouyuSite()
        let rooms = try await site.recommend(page: 1)
        let room = try XCTUnwrap(rooms.first)
        let qualities = try await site.qualities(for: room)
        let best = try XCTUnwrap(SiteRegistry.highestQuality(in: qualities))
        XCTAssertEqual(best.name, qualities.first?.name)
        let resolution = try await site.resolve(room: room, quality: best)
        let line = try XCTUnwrap(resolution.lines.first)
        XCTAssertTrue(line.url.hasPrefix("http"))
    }

    func testDouyinHighestQualityResolvesPlayableLine() async throws {
        let site = DouyinSite()
        let rooms = try await site.recommend(page: 1)
        let room = try XCTUnwrap(rooms.first)
        let qualities = try await site.qualities(for: room)
        let best = try XCTUnwrap(SiteRegistry.highestQuality(in: qualities))
        XCTAssertEqual(best.sort, qualities.map(\.sort).max())
        if qualities.contains(where: { $0.id == "origin" }) {
            XCTAssertEqual(best.id, "origin")
        }
        let resolution = try await site.resolve(room: room, quality: best)
        let line = try XCTUnwrap(resolution.lines.first)
        XCTAssertTrue(line.url.hasPrefix("http"))
        XCTAssertEqual(line.format, .flv)
    }

    func testDouyinCategoryRoomsHaveTitles() async throws {
        let site = DouyinSite()
        let categories = try await site.categories()
        let area = try XCTUnwrap(categories.first?.children.first)
        let rooms = try await site.rooms(in: area, page: 1)
        let room = try XCTUnwrap(rooms.first)
        XCTAssertNotEqual(room.title, room.roomId)
        XCTAssertFalse(room.nick.isEmpty)
    }

    func testSearchRankingPrefersStreamerNameOverRoomTitle() {
        let nameHit = LiveRoom(
            platform: .bilibili, roomId: "1", title: "今晚唱歌", nick: "爱晓青呀",
            cover: "", avatar: "", watching: "", area: "", status: .live
        )
        let titleHit = LiveRoom(
            platform: .bilibili, roomId: "2", title: "爱晓青呀粉丝房", nick: "路人主播",
            cover: "", avatar: "", watching: "", area: "", status: .live
        )
        let ranked = SearchRanking.preferStreamerName([titleHit, nameHit], keyword: "爱晓青呀")
        XCTAssertEqual(ranked.map(\.roomId), ["1", "2"])
    }

    func testBilibiliNameSearchFindsKnownStreamer() async throws {
        let site = BilibiliSite()
        let rooms = try await site.search("爱晓青呀", page: 1)
        let match = try XCTUnwrap(rooms.first { $0.nick.contains("爱晓青呀") || $0.roomId == "32619574" })
        XCTAssertEqual(match.roomId, "32619574")
        XCTAssertTrue(match.nick.contains("爱晓青呀"))
        if let first = rooms.first {
            XCTAssertTrue(first.nick.contains("爱晓青呀") || first.roomId == "32619574")
        }
    }

    func testHuyaHighestQualityResolvesPlayableLine() async throws {
        let site = HuyaSite()
        let rooms = try await site.recommend(page: 1)
        let room = try XCTUnwrap(rooms.first)
        let detail = try await site.detail(for: room)
        guard detail.isLive else { throw XCTSkip("推荐房间当前未开播") }
        let qualities = try await site.qualities(for: detail)
        let best = try XCTUnwrap(SiteRegistry.highestQuality(in: qualities))
        XCTAssertEqual(best.requestValue, "0")
        let resolution = try await site.resolve(room: detail, quality: best)
        XCTAssertFalse(resolution.lines.isEmpty)
    }
}
