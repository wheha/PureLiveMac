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

    func testBilibiliCategoriesAndAreaRoomsLoad() async throws {
        let site = BilibiliSite()
        let categories = try await site.categories()
        let parent = try XCTUnwrap(categories.first(where: { $0.children.contains(where: { $0.areaId != "0" }) }), "B 站应返回带子分区的分类")
        let allArea = parent.children.first(where: { $0.areaId == "0" })
            ?? LiveArea(platform: .bilibili, areaId: "0", areaType: parent.id, areaName: "全部", typeName: parent.name)
        let childArea = try XCTUnwrap(parent.children.first(where: { $0.areaId != "0" }))

        let allRooms = try await site.rooms(in: allArea, page: 1)
        XCTAssertFalse(allRooms.isEmpty, "B 站大分区(\(parent.name))应能加载到直播间")
        XCTAssertTrue(allRooms.allSatisfy(\.isLive))

        let childRooms = try await site.rooms(in: childArea, page: 1)
        XCTAssertFalse(childRooms.isEmpty, "B 站子分区(\(childArea.areaName))应能加载到直播间")
        XCTAssertTrue(childRooms.allSatisfy(\.isLive))

        let standaloneAll = LiveArea(platform: .bilibili, areaId: "0", areaType: "6", areaName: "全部", typeName: "单机游戏")
        let standaloneRooms = try await site.rooms(in: standaloneAll, page: 1)
        XCTAssertFalse(standaloneRooms.isEmpty, "B 站单机游戏全部应能加载到直播间")
        XCTAssertTrue(standaloneRooms.allSatisfy(\.isLive))
        XCTAssertTrue(standaloneRooms.allSatisfy { !$0.cover.isEmpty }, "B 站单机游戏房间应包含封面地址")
    }

    func testDouyuRecommendExcludesVideoLoopRooms() async throws {
        let site = DouyuSite()
        let rooms = try await site.recommend(page: 1)
        XCTAssertFalse(rooms.isEmpty, "斗鱼推荐列表不应为空")
        XCTAssertTrue(rooms.allSatisfy(\.isLive))

        let sample = Array(rooms.prefix(5))
        var liveCount = 0
        for room in sample {
            if let detail = try? await site.detail(for: room), detail.isLive {
                liveCount += 1
            }
        }
        XCTAssertGreaterThanOrEqual(liveCount, 4, "斗鱼推荐前 5 个房间中至少应有 4 个正在开播，实际为 \(liveCount)/\(sample.count)")
    }

    func testDouyinRecommendUsesConcurrentViewersNotCumulativeViews() async throws {
        let site = DouyinSite()
        let rooms = try await site.recommend(page: 1)
        XCTAssertFalse(rooms.isEmpty, "抖音推荐列表不应为空")
        XCTAssertTrue(rooms.allSatisfy { $0.audienceMetric == .online })
        XCTAssertTrue(rooms.allSatisfy { !$0.watching.contains("看过") }, "抖音观看人数不应包含累计『看过』文案")
    }

    func testBilibiliDetailResolvesOnlineRoomAudience() async throws {
        let site = BilibiliSite()
        let rooms = try await site.recommend(page: 1)
        let room = try XCTUnwrap(rooms.first)
        XCTAssertEqual(room.audienceMetric, .popularity)
        let detail = try await site.detail(for: room)
        guard detail.isLive else { throw XCTSkip("B 站推荐房间当前未开播") }
        XCTAssertEqual(detail.audienceMetric, .online, "B 站开播详情应升级为真实『房间观众』在线人数")
        XCTAssertFalse(detail.watching.isEmpty)
    }
}
