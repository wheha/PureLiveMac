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

    func testDouyuCategoriesAndAreaRoomsLoad() async throws {
        let site = DouyuSite()
        let categories = try await site.categories()
        XCTAssertFalse(categories.isEmpty, "斗鱼分区列表不应为空")
        let topNames = Set(categories.prefix(3).map(\.name))
        let gameNames: Set<String> = ["网游竞技", "单机热游", "手游休闲"]
        XCTAssertFalse(topNames.isDisjoint(with: gameNames), "斗鱼前 3 个分类应包含游戏分类，实际为 \(Array(topNames))")
        let firstCategory = try XCTUnwrap(categories.first)
        var areas = firstCategory.children
        if areas.isEmpty {
            areas = await site.fetchSubCategories(for: firstCategory)
        }
        let area = try XCTUnwrap(areas.first, "斗鱼分类下应有子分区")
        let rooms = try await site.rooms(in: area, page: 1)
        XCTAssertFalse(rooms.isEmpty, "斗鱼子分区下应能加载到直播间")
    }
}
