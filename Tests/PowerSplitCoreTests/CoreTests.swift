import XCTest
@testable import PowerSplitCore

final class CoreTests: XCTestCase {
    let m5 = ChipRegistry.loadAll().first { $0.id == "t8142" }!

    /// 2026-12-13 在 M5 MacBook Air 上抓的一组 SMC 读数。期望值是原来的 Python 看板（power.split）对同一组读数算出来的
    let smc: [String: Double] = [
        "PDTR": 0.0, "PHPS": 2.677, "PMVC": 3.671, "PP0b": 0.221, "PP1b": 0.983, "PP1l": 0.002, "PP2b": 0.048, "PP2l": 0.0,
        "PP3b": 0.006, "PP4b": 0.142, "PP5l": 0.001, "PP7b": 0.016, "PP7l": 0.043, "PP8l": 0.023, "PP9b": 0.012, "PP9l": 0.0,
        "PPBR": 6.026, "PPal": 0.0, "PPbb": 0.183, "PPbl": 0.002, "PPdb": 0.004, "PPeb": 0.003, "PPkl": 0.001, "PR4l": 0.005,
        "PR5b": 0.008, "PR6b": 0.0, "PR8b": 0.02, "PR9l": 0.0, "PRab": 0.002, "PRal": 0.0, "PRcb": 0.001, "PReb": 0.004,
        "PRfb": 0.001, "PSTR": 6.307, "Pb0f": 5.729,
    ]

    func testSplitMatchesDashboard() throws {
        let b = try XCTUnwrap(Breakdown.split(smc: smc, usb: 0, profile: m5))
        XCTAssertEqual(b.total, 6.307, accuracy: 1e-3)
        XCTAssertEqual(b.main, 3.671, accuracy: 1e-3)
        XCTAssertEqual(b.off, 2.636, accuracy: 1e-3)
        XCTAssertFalse(b.ac)
        XCTAssertEqual(m5.blockIDs, ["cpu_p", "cpu_e", "sram", "gpu", "dram"])
        for (got, want) in zip(b.blocks, [0.221, 0.183, 0.016, 0.983, 0.202]) { XCTAssertEqual(got, want, accuracy: 1e-3) }
        XCTAssertEqual(b.railsOther, 0.126, accuracy: 1e-3)
        XCTAssertEqual(b.rest, 1.94, accuracy: 1e-3)
        // 各块加起来必须正好等于整机：差值块就是这么定义的
        XCTAssertEqual(b.blocks.reduce(0, +) + b.railsOther + b.rest + b.usb + b.off, b.total, accuracy: 1e-9)
    }

    func testUSBAndAC() throws {
        var s = smc
        s["PDTR"] = 20
        let b = try XCTUnwrap(Breakdown.split(smc: s, usb: 6.1, profile: m5))
        XCTAssertTrue(b.ac)
        XCTAssertEqual(b.usb, 2.636, accuracy: 1e-3)     // 向外供电不会超过“整机 − 主轨”
        XCTAssertEqual(b.off, 0, accuracy: 1e-9)
    }

    func testMissingKeys() {
        XCTAssertNil(Breakdown.split(smc: ["PSTR": 5], usb: 0, profile: m5))
        var s = smc
        s["PSTR"] = nil
        XCTAssertEqual(Breakdown.split(smc: s, usb: 0, profile: m5)?.total, 6.026)      // 退回下一个整机键
    }

    func testRailPattern() {
        XCTAssertTrue(m5.isRail("PP0b")); XCTAssertTrue(m5.isRail("PR9l"))
        XCTAssertFalse(m5.isRail("PPBR")); XCTAssertFalse(m5.isRail("PSTR")); XCTAssertFalse(m5.isRail("PHPS")); XCTAssertFalse(m5.isRail("PP0bx"))
        XCTAssertTrue(m5.wants("PMVC")); XCTAssertTrue(m5.wants("PDTR")); XCTAssertFalse(m5.wants("Pb0f"))
    }

    func testScreenCalibration() throws {
        let cal = try XCTUnwrap(m5.screen["Mac17,3"])
        XCTAssertEqual(cal.expected(brightness: 0)!, 0.881, accuracy: 1e-9)
        XCTAssertEqual(cal.expected(brightness: 0.45)!, (1.503 + 2.582) / 2, accuracy: 1e-9)
        XCTAssertEqual(cal.expected(brightness: 1)!, 4.743, accuracy: 1e-9)
    }

    private func row(_ ts: Double, total: Double, gpu: Double = 1) -> PowerRow {
        PowerRow(ts: ts, b: Breakdown(total: total, main: total - 2, off: 2, usb: 0, ac: false, blocks: [0.2, 0.1, 0, gpu, 0.2],
                                      railsOther: 0.1, rest: total - 2 - 0.6 - gpu), bright: 0.5)
    }

    func testJumpDetection() {
        // 20 分钟 5 W，然后 20 分钟 8 W（GPU 多了 3 W），中间夹一个 10 秒的 20 W 毛刺
        var rows: [PowerRow] = []
        for i in 0..<480 {
            let t = 6000 + Double(i) * 5, up = t >= 7200
            rows.append(row(t, total: (up ? 8 : 5) + (t >= 6600 && t < 6610 ? 15 : 0), gpu: up ? 4 : 1))
        }
        let jumps = Attribution.jumps(rows)
        XCTAssertEqual(jumps.map(\.t), [7200])          // 台阶只报一次，毛刺不报
        XCTAssertEqual(jumps[0].delta, 3, accuracy: 0.01)

        let c = Attribution.compare(base: 6960...7200, after: 7200...7440, power: rows,
                                    cpu: [ProcRow(ts: 7000, use: ["A": 10]), ProcRow(ts: 7300, use: ["A": 12, "B": 50])],
                                    gpu: [ProcRow(ts: 7000, use: ["G": 5]), ProcRow(ts: 7300, use: ["G": 55])], parts: Part.all(m5))
        XCTAssertEqual(c.parts[0].id, "gpu")
        XCTAssertEqual(c.parts[0].delta, 3, accuracy: 0.05)
        XCTAssertEqual(c.cpu.items[0].name, "B")
        XCTAssertEqual(c.gpu.items[0].delta, 50, accuracy: 1e-9)
        let why = Attribution.explain(c)
        XCTAssertTrue(why.contains("GPU +3.00 W"), why)
        XCTAssertTrue(why.contains("G（5% → 55%）"), why)
    }

    func testNoComparisonAcrossMissingData() {
        let c = Attribution.compare(base: 0...10, after: 10...20, power: [row(5, total: 5)], cpu: [], gpu: [], parts: Part.all(m5))
        XCTAssertNil(c.total)
        XCTAssertFalse(c.cpu.comparable)
    }
}
