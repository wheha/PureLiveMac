import XCTest
@testable import PureLiveMac

final class LoginQualityTests: XCTestCase {
    func testCookieMergeKeepsAnonymousAndLoginValues() {
        let merged = CookieSupport.merge(
            "buvid3=anon; buvid4=anon4;",
            "SESSDATA=login-session; buvid3=from-login"
        )
        let jar = CookieSupport.parse(merged)
        XCTAssertEqual(jar["SESSDATA"], "login-session")
        XCTAssertEqual(jar["buvid3"], "from-login")
        XCTAssertEqual(jar["buvid4"], "anon4")
        XCTAssertFalse(CookieSupport.looksLoggedIn(.bilibili, cookie: "buvid3=anon"))
        XCTAssertTrue(CookieSupport.looksLoggedIn(.bilibili, cookie: merged))
    }

    func testLoginDetectionDoesNotTreatAnonymousCookiesAsLogin() {
        XCTAssertFalse(CookieSupport.looksLoggedIn(.douyu, cookie: "dy_did=abc; acf_did=abc"))
        XCTAssertTrue(CookieSupport.looksLoggedIn(.douyu, cookie: "acf_uid=12; acf_auth=token"))
        XCTAssertFalse(CookieSupport.looksLoggedIn(.huya, cookie: ""))
        XCTAssertTrue(CookieSupport.looksLoggedIn(.huya, cookie: "yyuid=123456"))
        XCTAssertFalse(CookieSupport.looksLoggedIn(.douyin, cookie: "ttwid=anon"))
        XCTAssertTrue(CookieSupport.looksLoggedIn(.douyin, cookie: "ttwid=anon; sessionid=logged"))
    }

    func testRedactedDiagnosticsHideSessionValues() {
        let text = CookieSupport.redacted("Cookie SESSDATA=secret-value; acf_auth=douyu-secret; sessionid=dy-secret")
        XCTAssertFalse(text.contains("secret-value"))
        XCTAssertFalse(text.contains("douyu-secret"))
        XCTAssertFalse(text.contains("dy-secret"))
        XCTAssertTrue(text.contains("SESSDATA=***"))
    }

    func testAccountStoreKeepsCookieAndClearsOnLogout() {
        let store = AccountStore(storage: MemoryAccountStorage())
        store.save(platform: .bilibili, cookie: "SESSDATA=fixture; DedeUserID=42", displayName: "测试用户")
        XCTAssertTrue(store.isLoggedIn(.bilibili))
        XCTAssertEqual(store.account(for: .bilibili)?.displayName, "测试用户")
        XCTAssertEqual(CookieSupport.value(store.cookie(for: .bilibili), name: "SESSDATA"), "fixture")
        store.logout(.bilibili)
        XCTAssertFalse(store.isLoggedIn(.bilibili))
        XCTAssertTrue(store.cookie(for: .bilibili).isEmpty)
    }

    func testAccountStoreRejectsCookieWithoutLoginMarker() {
        let store = AccountStore(storage: MemoryAccountStorage())
        store.save(platform: .douyin, cookie: "ttwid=anonymous-only")
        XCTAssertFalse(store.isLoggedIn(.douyin))
    }

    func testStreamCookieUsesLoginSessionWhenPresent() {
        let anonymous = "buvid3=device;buvid4=device4;"
        let loggedOut = CookieSupport.merge(anonymous, "")
        XCTAssertFalse(loggedOut.contains("SESSDATA="))
        let loggedIn = CookieSupport.merge(anonymous, "SESSDATA=account-session; DedeUserID=7")
        XCTAssertTrue(CookieSupport.looksLoggedIn(.bilibili, cookie: loggedIn))
        XCTAssertTrue(loggedIn.contains("buvid3=device"))
    }

    func testBilibiliUnloggedSessionStopsAtGrantedSuperClear() {
        let qualities = QualityPolicy.bilibiliQualities(
            accept: [10000, 400, 250],
            grantedQn: 250,
            descriptions: [10000: "原画", 400: "蓝光", 250: "超清"],
            name: { "qn \($0)" }
        )
        XCTAssertEqual(QualityPolicy.highestPlayable(in: qualities)?.name, "超清")
        XCTAssertEqual(qualities.map(\.sort), [250])
        XCTAssertFalse(qualities.contains(where: { $0.sort >= 400 }))
    }

    func testBilibiliLoggedInSessionUnlocksOriginalQuality() {
        let unlogged = QualityPolicy.bilibiliQualities(
            accept: [10000, 400, 250],
            grantedQn: 250,
            descriptions: [10000: "原画", 400: "蓝光", 250: "超清"],
            name: { "qn \($0)" }
        )
        let loggedIn = QualityPolicy.bilibiliQualities(
            accept: [10000, 400, 250],
            grantedQn: 10000,
            descriptions: [10000: "原画", 400: "蓝光", 250: "超清"],
            name: { "qn \($0)" }
        )
        XCTAssertEqual(QualityPolicy.highestPlayable(in: unlogged)?.sort, 250)
        XCTAssertEqual(QualityPolicy.highestPlayable(in: loggedIn)?.name, "原画")
        XCTAssertGreaterThan(
            QualityPolicy.highestPlayable(in: loggedIn)!.sort,
            QualityPolicy.highestPlayable(in: unlogged)!.sort
        )
    }

    func testDouyuUnloggedAppliedRateDropsOriginal() {
        let rates = [(0, "原画1080P60"), (4, "蓝光4M"), (3, "超清"), (2, "高清")]
        let unlogged = QualityPolicy.douyuQualities(rates: rates, appliedRate: 4)
        XCTAssertEqual(QualityPolicy.highestPlayable(in: unlogged)?.name, "蓝光4M")
        XCTAssertFalse(unlogged.contains(where: { $0.requestValue == "0" }))
        XCTAssertEqual(unlogged.map(\.name), ["蓝光4M", "超清", "高清"])
    }

    func testDouyuLoggedInAppliedOriginalUnlocksHighest() {
        let rates = [(0, "原画1080P60"), (4, "蓝光4M"), (3, "超清"), (2, "高清")]
        let unlogged = QualityPolicy.douyuQualities(rates: rates, appliedRate: 4)
        let loggedIn = QualityPolicy.douyuQualities(rates: rates, appliedRate: 0)
        XCTAssertEqual(QualityPolicy.highestPlayable(in: loggedIn)?.requestValue, "0")
        XCTAssertEqual(QualityPolicy.highestPlayable(in: loggedIn)?.name, "原画1080P60")
        XCTAssertGreaterThan(
            QualityPolicy.highestPlayable(in: loggedIn)!.sort,
            QualityPolicy.highestPlayable(in: unlogged)!.sort
        )
    }

    func testHuyaLoginIncludesFourKWhileAnonymousKeepsSourceWithoutFourK() {
        let rates = [(name: "4K", bitRate: 20000), (name: "蓝光30M", bitRate: 0), (name: "超清", bitRate: 2000)]
        let unlogged = QualityPolicy.huyaQualities(rates: rates, loggedIn: false)
        let loggedIn = QualityPolicy.huyaQualities(rates: rates, loggedIn: true)
        XCTAssertEqual(QualityPolicy.highestPlayable(in: unlogged)?.requestValue, "0")
        XCTAssertFalse(unlogged.contains(where: { $0.name.contains("4K") }))
        XCTAssertTrue(loggedIn.contains(where: { $0.name.contains("4K") }))
        XCTAssertEqual(QualityPolicy.highestPlayable(in: loggedIn)?.requestValue, "0")
    }

    func testDouyinHighestQualityStillPrefersOrigin() {
        let qualities = [
            LiveQuality(id: "hd", name: "超清", sort: 4_000_000, requestValue: "hd"),
            LiveQuality(id: "origin", name: "原画", sort: 6_000_000, requestValue: "origin"),
            LiveQuality(id: "sd", name: "高清", sort: 3_000_000, requestValue: "sd"),
        ]
        XCTAssertEqual(QualityPolicy.highestPlayable(in: qualities)?.id, "origin")
    }

    func testUnloggedLiveResolveStillReturnsPlayableBilibiliLine() async throws {
        let site = BilibiliSite()
        let rooms = try await site.recommend(page: 1)
        let room = try XCTUnwrap(rooms.first)
        let qualities = try await site.qualities(for: room)
        let best = try XCTUnwrap(SiteRegistry.highestQuality(in: qualities))
        let resolution = try await site.resolve(room: room, quality: best)
        XCTAssertFalse(resolution.lines.isEmpty)
        XCTAssertFalse(resolution.appliedQualityName.isEmpty)
    }
}
