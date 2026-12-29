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

    func testPressureReason() {
        let m = SystemStats.Memory(app: 8.7, wired: 6.1, compressed: 11.3, cached: 5.0, free: 0.1)
        func why(_ level: Int, _ c: Double, _ d: Double, _ out: Double, _ mem: SystemStats.Memory?) -> LocalizedText? {
            Overview.pressureReason(level, memory: mem, compressMBs: c, decompressMBs: d, swapOutMBs: out)
        }
        // 正常、未知：数字再大也不出原因
        XCTAssertNil(why(1, 72, 78, 50, m)); XCTAssertNil(why(0, 72, 78, 50, m))
        // 用户截图那一刻：换出为 0，不能说在用硬盘
        let busy = why(2, 72.1, 78.5, 0, m)
        XCTAssertEqual(busy?.zh, "内存吃紧，系统在反复压缩、解压数据来腾地方，压缩后的数据占了 11.3 GB。")
        // 换出优先于压缩；危急时语气跟着变
        let swap = why(4, 72, 78, 12, m)
        XCTAssertEqual(swap?.zh, "内存严重吃紧，系统正在把一部分数据挪到硬盘（12.0 MB/s），App 可能变慢。")
        // 只压不解，不能说“反复”
        let still = why(2, 5, 0, 0.1, m)
        XCTAssertEqual(still?.zh, "内存吃紧，系统把一部分数据压缩起来省地方，压缩后仍占 11.3 GB。")
        // 读不到构成：只报等级，不编数字
        let none = why(2, 0, 0, 0, nil), critical = why(4, 0, 0, 0, nil)
        XCTAssertEqual(none?.zh, "系统报告内存吃紧。")
        XCTAssertEqual(critical?.zh, "系统报告内存严重吃紧。")
        // 内核锁定占大头、压缩器几乎没占：不能拿压缩当原因
        XCTAssertEqual(why(2, 0, 0, 0, .init(app: 4, wired: 25, compressed: 0.02, cached: 2, free: 0.1)), none)
        // 128 GB 机器上残留 1.2 GB 压缩页（不到 1%）也不算；8 GB 机器上 0.8 GB（一成）要提
        XCTAssertEqual(why(2, 0, 0, 0, .init(app: 20, wired: 100, compressed: 1.2, cached: 6, free: 0.5)), none)
        XCTAssertTrue(why(2, 0, 0, 0, .init(app: 4, wired: 2, compressed: 0.8, cached: 1, free: 0.1))?.zh.contains("仍占 0.8 GB") == true)
        // 压缩器占得少，但正在反复压缩解压：照说现象，省掉占用
        let churn = why(2, 40, 30, 0, .init(app: 5, wired: 2, compressed: 0.2, cached: 0.6, free: 0.1))
        XCTAssertEqual(churn?.zh, "内存吃紧，系统在反复压缩、解压数据来腾地方。")
        for t in [busy, swap, still, none, critical, churn] {
            XCTAssertFalse(t?.en.isEmpty ?? true)
            XCTAssertNil(t?.en.range(of: "\\p{Han}", options: .regularExpression))
        }
    }
}

final class ThermalSeriesTests: XCTestCase {
    private func sample(_ ts: Double, level: Int, p: Double) -> ThermalSeries.Sample {
        .init(ts: ts, dt: 5, level: level, v: [.pGHz: p])
    }

    func testBucketsWeightAndGaps() {
        let s = [sample(5, level: 0, p: 1), sample(10, level: 2, p: 3), sample(95, level: 0, p: 2)]
        let b = ThermalSeries.buckets(s, from: 0, to: 100, count: 4)
        XCTAssertEqual(b.count, 4)
        XCTAssertEqual(b[0]?.v[.pGHz] ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(b[0]?.level, 2)          // 一格里取最高等级
        XCTAssertNil(b[1]); XCTAssertNil(b[2])  // 没数据的格子是空白
        XCTAssertEqual(b[3]?.v[.pGHz] ?? 0, 2, accuracy: 1e-9)
    }

    /// 60 秒的分钟行喂进 15 秒一格：摊满它覆盖的 4 格，后面没数据的格子仍是空白
    func testMinuteRowsSpreadOverNarrowBuckets() {
        let m = ThermalSeries.Sample(ts: 60, dt: 60, level: 1, v: [.pGHz: 3])
        let b = ThermalSeries.buckets([m], from: 0, to: 120, count: 8)
        for i in 0..<4 { XCTAssertEqual(b[i]?.v[.pGHz] ?? 0, 3, accuracy: 1e-9); XCTAssertEqual(b[i]?.level, 1) }
        for i in 4..<8 { XCTAssertNil(b[i]) }
        // 跨格的样本按重叠秒数加权：[50, 70] 一半落在第 3 格（45–60），一半落在第 4 格
        let x = ThermalSeries.Sample(ts: 70, dt: 20, level: nil, v: [.pGHz: 1])
        let c = ThermalSeries.buckets([m, x], from: 0, to: 120, count: 8)
        XCTAssertEqual(c[3]?.v[.pGHz] ?? 0, (3 * 15 + 1 * 10) / 25, accuracy: 1e-9)
        XCTAssertEqual(c[4]?.v[.pGHz] ?? 0, 1, accuracy: 1e-9)
        XCTAssertNil(c[5])
        XCTAssertEqual(ThermalSeries.overlaps(end: 60, dt: 60, t0: 0, w: 15, n: 8).map(\.1), [15, 15, 15, 15])
    }

    func testThermalWatch() {
        // 退出时 Heavy，重开时 Nominal：补记 2 → 0，从现在起
        let r = Thermal.Watch.onLaunch(last: .init(ts: 100, from: 1, to: 2), current: 0, now: 500)
        XCTAssertEqual(r.record, .init(ts: 500, from: 2, to: 0)); XCTAssertEqual(r.since, 500)
        // 没变：不补记，沿用库里那条的时刻
        let s = Thermal.Watch.onLaunch(last: .init(ts: 100, from: 1, to: 2), current: 2, now: 500)
        XCTAssertNil(s.record); XCTAssertEqual(s.since, 100)
        // 库里没有：不知道何时进入的
        XCTAssertNil(Thermal.Watch.onLaunch(last: nil, current: 0, now: 500).since)
        // 通知来时当前点才开始 0.3 秒：记下变化但不切点；3 秒：切点
        XCTAssertTrue(Thermal.Watch.onChange(old: 0, new: 1, sincePointStart: 0.3) == (true, false))
        XCTAssertTrue(Thermal.Watch.onChange(old: 0, new: 1, sincePointStart: 3) == (true, true))
        XCTAssertTrue(Thermal.Watch.onChange(old: 1, new: 1, sincePointStart: 3) == (false, false))
        XCTAssertTrue(Thermal.Watch.onChange(old: nil, new: 1, sincePointStart: 3) == (false, true))
    }

    func testLevelStatsMergePointsAndMinutes() {
        var m = Store.Minute()
        m.awake = 60
        m.lv["1"] = [60, 30, 30 * 3.0, 30 * 3.5, 30, 60 * 8]
        let stats = ThermalSeries.levelStats(points: [], minutes: [m, m], blockIDs: [], nP: 4)
        XCTAssertEqual(stats.count, 1)
        XCTAssertEqual(stats[0].level, 1)
        XCTAssertEqual(stats[0].seconds, 120)
        XCTAssertEqual(stats[0].fullGHz ?? 0, 3.0, accuracy: 1e-9)
        XCTAssertEqual(stats[0].fullCap ?? 0, 3.5, accuracy: 1e-9)
        XCTAssertEqual(stats[0].watts ?? 0, 8, accuracy: 1e-9)
    }
}
