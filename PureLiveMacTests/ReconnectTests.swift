import XCTest
@testable import PureLiveMac

final class ReconnectTests: XCTestCase {
    func testBilibiliExpiresQueryIsReadAsRenewalTime() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/live.flv?expires=1797845677&qn=10000"))
        let expiry = try XCTUnwrap(StreamRenewal.expiryDate(for: url, openedAt: Date(timeIntervalSince1970: 1_797_840_000)))
        XCTAssertEqual(expiry.timeIntervalSince1970, 1_797_845_677, accuracy: 0.1)
    }

    func testHuyaWsTimeIsNotTreatedAsAHardCutoff() throws {
        let expirySeconds = TimeInterval(Int("6b28e65a", radix: 16)!)
        let opened = Date(timeIntervalSince1970: expirySeconds - 300)
        let url = try XCTUnwrap(URL(string: "https://example.com/live.flv?wsTime=6b28e65a&wsSecret=abc"))
        XCTAssertNil(StreamRenewal.expiryDate(for: url, openedAt: opened))
    }

    func testDouyinWsTimeAtOpenIsNotTreatedAsExpiry() throws {
        let opened = Date(timeIntervalSince1970: TimeInterval(Int("6b28e4a2", radix: 16)!))
        let url = try XCTUnwrap(URL(string: "https://example.com/live.flv?keeptime=00093a80&wsTime=6b28e4a2"))
        XCTAssertNil(StreamRenewal.expiryDate(for: url, openedAt: opened))
    }

    func testDouyuExpire300WithoutExpire0RenewsAtFiveMinutes() throws {
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try XCTUnwrap(URL(string: "https://example.com/live.flv?expire=300&fcdn=ws"))
        let expiry = try XCTUnwrap(StreamRenewal.expiryDate(for: url, openedAt: opened))
        XCTAssertEqual(expiry.timeIntervalSince(opened), 300, accuracy: 0.1)
    }

    func testDouyuExpire0DoesNotInventAFiveMinuteCutoff() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/live.flv?expire=300&fcdn=ws&expire=0"))
        XCTAssertNil(StreamRenewal.expiryDate(for: url, openedAt: Date()))
    }

    func testRetryDelayStaysShortSoPlaybackDoesNotSitInALongStall() {
        XCTAssertEqual(StreamRenewal.retryDelay(attempt: 1), 1, accuracy: 0.01)
        XCTAssertEqual(StreamRenewal.retryDelay(attempt: 2), 2, accuracy: 0.01)
        XCTAssertEqual(StreamRenewal.retryDelay(attempt: 3), 4, accuracy: 0.01)
        XCTAssertEqual(StreamRenewal.retryDelay(attempt: 8), 4, accuracy: 0.01)
    }
}
