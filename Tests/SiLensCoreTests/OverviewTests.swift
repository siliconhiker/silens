import XCTest
@testable import SiLensCore

final class OverviewTests: XCTestCase {
    func testCoreLoadsWrapAround() {
        // 32 位累计 tick 环绕之后求差仍然对
        let prev: [(busy: UInt32, total: UInt32)] = [(UInt32.max - 9, UInt32.max - 19), (0, 0)]
        let cur: [(busy: UInt32, total: UInt32)] = [(10, 20), (0, 0)]
        let l = CPUTopology.coreLoads(cur, prev)
        XCTAssertEqual(l[0], 0.5, accuracy: 1e-9)
        XCTAssertEqual(l[1], 0)
    }

    func testHeadlineOrder() {
        let clamp = Overview.headline(.init(totalW: 5, top: ("Safari", 2), level: 2, clamped: true, src: 0, batteryMinutes: 300))
        XCTAssertTrue(clamp.zh.hasPrefix("Mac 正在被系统限速"))
        let busy = Overview.headline(.init(totalW: 8, top: ("Safari", 3), level: 1, clamped: false, src: 0, batteryMinutes: 330))
        XCTAssertTrue(busy.zh.contains("最耗电的是 Safari（3.0 W）"))
        XCTAssertTrue(busy.zh.contains("Moderate"))
        XCTAssertTrue(busy.en.contains("5 h 30 min"))
        let quiet = Overview.headline(.init(totalW: 4, top: ("Mail", 0.1), level: 0, clamped: false, src: 2, batteryMinutes: nil))
        XCTAssertTrue(quiet.zh.contains("没有哪个 App 特别耗电"))
        XCTAssertTrue(quiet.en.hasSuffix("Charging."))
        for t in [clamp, busy, quiet] { XCTAssertNil(t.en.range(of: "\\p{Han}", options: .regularExpression)) }
    }
}
