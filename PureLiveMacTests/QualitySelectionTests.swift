import XCTest
@testable import PureLiveMac

final class QualitySelectionTests: XCTestCase {
    func testHighestQualityUsesSortNotIdentifier() {
        let qualities = [
            LiveQuality(id: "3", name: "流畅", sort: 1, requestValue: "3"),
            LiveQuality(id: "0", name: "原画", sort: 4, requestValue: "0"),
            LiveQuality(id: "2", name: "高清", sort: 2, requestValue: "2"),
        ]
        XCTAssertEqual(SiteRegistry.highestQuality(in: qualities)?.name, "原画")
    }
}
