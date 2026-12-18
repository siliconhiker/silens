import CoreGraphics
import XCTest
@testable import SiLensCore

final class BreakdownTests: XCTestCase {
    let m5 = ChipRegistry.loadAll().first { $0.id == "t8142" }!
    let m1 = ChipRegistry.loadAll().first { $0.id == "t8103" }!

    /// 2026-12-13 在 M5 MacBook Air 上抓的一组 SMC 读数。期望值是原来的 Python 看板（power.split）对同一组读数算出来的
    let smc: [String: Double] = [
        "PDTR": 0.0, "PHPS": 2.677, "PMVC": 3.671, "PP0b": 0.221, "PP1b": 0.983, "PP1l": 0.002, "PP2b": 0.048, "PP2l": 0.0,
        "PP3b": 0.006, "PP4b": 0.142, "PP5l": 0.001, "PP7b": 0.016, "PP7l": 0.043, "PP8l": 0.023, "PP9b": 0.012, "PP9l": 0.0,
        "PPBR": 6.026, "PPal": 0.0, "PPbb": 0.183, "PPbl": 0.002, "PPdb": 0.004, "PPeb": 0.003, "PPkl": 0.001, "PR4l": 0.005,
        "PR5b": 0.008, "PR6b": 0.0, "PR8b": 0.02, "PR9l": 0.0, "PRab": 0.002, "PRal": 0.0, "PRcb": 0.001, "PReb": 0.004,
        "PRfb": 0.001, "PSTR": 6.307, "Pb0f": 5.729,
    ]

    /// 2026-12-13 在 M1 MacBook Air (MacBookAir10,1) 上抓的一组连续读写实测 SMC 读数（6 个模块均有非零读数）
    let smcM1: [String: Double] = [
        "PDTR": 0.0, "PHPB": 65.0, "PHPC": 12.606, "PHPM": 1.0, "PHPS": 7.17, "PMVC": 12.207,
        "PP0b": 2.043, "PP0l": 0.039, "PP1b": 1.803, "PP2b": 0.643, "PP3b": 0.0, "PP3l": 0.001,
        "PP7b": 0.306, "PP7l": 0.015, "PP8b": 0.0, "PP9b": 0.043, "PP9l": 0.0, "PPBR": 16.661,
        "PPbb": 0.025, "PPeb": 0.0, "PR4b": 0.358, "PR4l": 0.015, "PR5b": 0.0, "PR6b": 0.933,
        "PR8l": 0.133, "PRab": 0.0, "PRbl": 0.004, "PRcb": 0.0, "PRcl": 0.12, "PRdb": 0.0,
        "PRkl": 0.001, "PSTR": 14.241, "PZl0": 65.0, "Pb0f": 16.69,
    ]

    func testSplitMatchesDashboard() throws {
        let b = try XCTUnwrap(Breakdown.split(smc: smc, usb: 0, profile: m5))
        XCTAssertEqual(b.total, 6.307, accuracy: 1e-3)
        XCTAssertEqual(b.main, 3.671, accuracy: 1e-3)
        XCTAssertEqual(b.off, 2.636, accuracy: 1e-3)
        XCTAssertEqual(m5.blockIDs, ["cpu_p", "cpu_e", "sram", "gpu", "dram"])
        for (got, want) in zip(b.blocks, [0.221, 0.183, 0.016, 0.983, 0.202]) { XCTAssertEqual(got, want, accuracy: 1e-3) }
        XCTAssertEqual(b.railsOther, 0.126, accuracy: 1e-3)
        XCTAssertEqual(b.rest, 1.94, accuracy: 1e-3)
        XCTAssertEqual(b.blocks.reduce(0, +) + b.railsOther + b.rest + b.usb + b.off, b.total, accuracy: 1e-9)
    }

    func testUSBAndMissingKeys() throws {
        let b = try XCTUnwrap(Breakdown.split(smc: smc, usb: 6.1, profile: m5))
        XCTAssertEqual(b.usb, 2.636, accuracy: 1e-3)
        XCTAssertEqual(b.off, 0, accuracy: 1e-9)
        XCTAssertNil(Breakdown.split(smc: ["PSTR": 5], usb: 0, profile: m5))
        var s = smc
        s["PSTR"] = nil
        // M5 只认 PSTR，不退回带零点偏置的 PPBR
        XCTAssertNil(Breakdown.split(smc: s, usb: 0, profile: m5))
        // keys.total 写了多个键时按顺序取第一个读得到的
        var p = m5
        p.keys.total = ["PSTR", "PPBR"]
        XCTAssertEqual(Breakdown.split(smc: s, usb: 0, profile: p)?.total, 6.026)
    }

    func testLossEstimates() {
        // 接电源 20 W：输入损耗 0.07 × (20 − 6) = 0.98 W；USB 有设备：升压损耗 0.55 W
        let a = Breakdown.lossEstimates(total: 20, off: 4, usb: 1.0, src: 1, profile: m5)
        XCTAssertEqual(a.ac, 0.98, accuracy: 1e-9); XCTAssertEqual(a.usb, 0.55, accuracy: 1e-9)
        // 用电池、没接设备：都是 0
        XCTAssertEqual(Breakdown.lossEstimates(total: 20, off: 4, usb: 0, src: 0, profile: m5).ac, 0)
        // 正在充电（0.3 起和看板一致）：按整机和适配器输入里大的估算，0.07 × (50 − 6) = 3.08，被“其他” 4 W 封住前不缩
        XCTAssertEqual(Breakdown.lossEstimates(total: 20, off: 4, usb: 0, src: 2, acIn: 50, profile: m5).ac, 3.08, accuracy: 1e-9)
        XCTAssertEqual(Breakdown.lossEstimates(total: 20, off: 4, usb: 0, src: 2, profile: m5).ac, 0.98, accuracy: 1e-9)
        // 合计不超过“其他”本身
        let c = Breakdown.lossEstimates(total: 30, off: 1, usb: 1.0, src: 1, profile: m5)
        XCTAssertEqual(c.ac + c.usb, 1, accuracy: 1e-9)
    }

    func testProfileFields() {
        XCTAssertTrue(m5.isRail("PP0b")); XCTAssertFalse(m5.isRail("PPBR")); XCTAssertFalse(m5.isRail("PP0bx"))
        XCTAssertEqual(m5.blockIndices(.cpuP), [0]); XCTAssertEqual(m5.blockIndices(.cpuShared), [2]); XCTAssertEqual(m5.blockIndices(.gpu), [3])
        XCTAssertNotNil(m5.gpuPeakWatts); XCTAssertNotNil(m5.conversionLossRatio)
        let cal = m5.screen["Mac17,3"]!
        XCTAssertEqual(cal.expected(brightness: 0.45)!, (1.503 + 2.582) / 2, accuracy: 1e-9)
    }

    func testM1SplitMatchesMeasured() throws {
        let b = try XCTUnwrap(Breakdown.split(smc: smcM1, usb: 0, profile: m1))
        XCTAssertFalse(b.ac)
        XCTAssertEqual(b.total, 14.241, accuracy: 1e-3)
        XCTAssertEqual(b.main, 12.207, accuracy: 1e-3)
        XCTAssertEqual(b.off, 2.034, accuracy: 1e-3)
        XCTAssertEqual(m1.blockIDs, ["cpu_p", "cpu_e", "sram", "gpu", "dram", "ssd"])
        for (got, want) in zip(b.blocks, [2.043, 0.025, 0.306, 1.803, 1.044, 0.933]) { XCTAssertEqual(got, want, accuracy: 1e-3) }
        XCTAssertEqual(b.railsOther, 0.328, accuracy: 1e-3)
        XCTAssertEqual(b.rest, 5.725, accuracy: 1e-3)
        XCTAssertEqual(b.blocks.reduce(0, +) + b.railsOther + b.rest + b.usb + b.off, b.total, accuracy: 1e-9)
    }

    func testACFromExternalNotBatteryKey() throws {
        // M5 接电源、电池不充不放时 PPBR 仍读约 1.2 W（零点偏置），适配器输入偶尔读到 0 时只能靠 ExternalConnected 补判
        var s = smc
        s["PDTR"] = 0; s["PPBR"] = 1.25
        XCTAssertEqual(Breakdown.split(smc: s, usb: 0, profile: m5)?.ac, false)
        XCTAssertEqual(Breakdown.split(smc: s, usb: 0, profile: m5, external: true)?.ac, true)
        // 用电池时即使 PPBR 读得很小也不算接电源（以前 < 0.5 W 会误判）
        s["PPBR"] = 0.3
        XCTAssertEqual(Breakdown.split(smc: s, usb: 0, profile: m5, external: false)?.ac, false)
        s["PDTR"] = 6.3
        XCTAssertEqual(Breakdown.split(smc: s, usb: 0, profile: m5, external: false)?.ac, true)
    }

    func testM1ACAndProfileFields() throws {
        // M1 只认 PSTR，不退回有零点偏置的 PPBR；只用 PDTR 判接电源
        var noPSTR = smcM1
        noPSTR["PSTR"] = nil
        XCTAssertNil(Breakdown.split(smc: noPSTR, usb: 0, profile: m1))
        var onAC = smcM1
        onAC["PDTR"] = 14.5
        XCTAssertEqual(Breakdown.split(smc: onAC, usb: 0, profile: m1)?.ac, true)
        XCTAssertTrue(m1.isRail("PR4b")); XCTAssertTrue(m1.isRail("PR6b"))
        XCTAssertFalse(m1.isRail("PPBR")); XCTAssertFalse(m1.isRail("PZl0")); XCTAssertFalse(m1.isRail("PHPC"))
        XCTAssertEqual(m1.blockIndices(.cpuP), [0]); XCTAssertEqual(m1.blockIndices(.cpuE), [1])
        XCTAssertEqual(m1.blockIndices(.cpuShared), [2]); XCTAssertEqual(m1.blockIndices(.gpu), [3])
        XCTAssertEqual(m1.batteryNominalVolts?["MacBookAir10,1"] ?? 0, 11.39, accuracy: 1e-2)
        let cal = try XCTUnwrap(m1.screen["MacBookAir10,1"])
        XCTAssertEqual(cal.screenOffWatts ?? -1, 0.33, accuracy: 1e-3)
        XCTAssertEqual(cal.expected(brightness: 0.5)!, 3.333, accuracy: 1e-3)
        // 未标定 acInputLoss / usbBoostLossWatts 时估算损耗应为 0
        let loss = Breakdown.lossEstimates(total: 20, off: 4, usb: 1.0, src: 1, profile: m1)
        XCTAssertEqual(loss.ac, 0, accuracy: 1e-9)
        XCTAssertEqual(loss.usb, 0, accuracy: 1e-9)
    }
}

final class PresenceTests: XCTestCase {
    func w(_ pid: Int32, _ x: Double, _ y: Double, _ w: Double, _ h: Double, layer: Int = 0) -> Presence.Window {
        Presence.Window(pid: pid, layer: layer, rect: CGRect(x: x, y: y, width: w, height: h), alpha: 1)
    }

    func testOcclusion() {
        // 1 号最大化盖住 2 号；3 号露出一半；4 号是 1×1 的隐藏窗口；5 号是画中画
        let ws = [w(5, 1000, 600, 300, 170, layer: 3), w(1, 0, 0, 1470, 900), w(2, 100, 100, 800, 600), w(3, 1000, 0, 900, 600), w(4, 1600, 700, 1, 1)]
        let v = Presence.visiblePids(ws)
        XCTAssertTrue(v.contains(1)); XCTAssertFalse(v.contains(2)); XCTAssertTrue(v.contains(3)); XCTAssertFalse(v.contains(4)); XCTAssertTrue(v.contains(5))
    }
}

final class ScreenCurveTests: XCTestCase {
    func testBucketsAndInterpolation() {
        var c = ScreenCurve()
        // 80% 桶攒够（来自两个小时），50% 桶空
        for i in 0..<70 { c.add(brightness: 0.78, otherWatts: 3.4 + (i % 7 == 0 ? 1.0 : 0), seconds: 30, hour: i < 35 ? 1 : 2) }
        XCTAssertNotNil(c.value(brightness: 0.78))
        XCTAssertEqual(c.value(brightness: 0.78)!, 3.45, accuracy: 0.051)   // 第 25 百分位，键盘背光的尖峰被挡在外面
        XCTAssertNil(c.value(brightness: 0.5))
        XCTAssertNil(c.screenOff)
        // 取证时不收样本由调用方保证；只有一个小时的样本不算攒够
        var d = ScreenCurve()
        for _ in 0..<100 { d.add(brightness: 0.3, otherWatts: 1.1, seconds: 30, hour: 5) }
        XCTAssertNil(d.value(brightness: 0.3))
        // 单调：高亮度的桶比低亮度低时，取低亮度的值
        for _ in 0..<70 { c.add(brightness: 0.73, otherWatts: 3.6, seconds: 30, hour: 3); c.add(brightness: 0.73, otherWatts: 3.6, seconds: 0, hour: 4) }
        XCTAssertGreaterThanOrEqual(c.value(brightness: 0.78)!, c.value(brightness: 0.73)! - 1e-9)
    }
}

final class AttributionTests: XCTestCase {
    let m5 = ChipRegistry.loadAll().first { $0.id == "t8142" }!

    func row(_ ts: Double, _ dt: Double, total: Double, gpu: Double = 1, apps: [AppRecord] = []) -> PowerRow {
        PowerRow(ts: ts, dt: dt, b: Breakdown(total: total, main: total - 2, off: 2, usb: 0, ac: false, blocks: [0.2, 0.1, 0, gpu, 0.2],
                                               railsOther: 0.1, rest: total - 2 - 0.6 - gpu), src: 0, bright: 0.5, apps: apps)
    }

    func testJumpsAndDtWeighting() {
        var rows: [PowerRow] = []
        var t = 6000.0
        while t < 8400 { let up = t >= 7200; rows.append(row(t, 30, total: up ? 8 : 5, gpu: up ? 4 : 1)); t += 30 }
        let jumps = Attribution.jumps(rows)
        XCTAssertEqual(jumps.map(\.t), [7200])
        XCTAssertEqual(jumps[0].delta, 3, accuracy: 0.05)

        // 前 2 分钟是 5 秒行（高）、后 2 分钟是 30 秒行（低）：按时长加权的平均是 (10 + 4) / 2 = 7
        var mixed: [PowerRow] = [row(8990, 30, total: 5)]
        for i in 1...24 { mixed.append(row(9000 + Double(i) * 5, 5, total: 10)) }
        for i in 1...4 { mixed.append(row(9120 + Double(i) * 30, 30, total: 4)) }
        let c = Attribution.compare(base: 8000...9000, after: 9000...9240, rows: mixed, parts: Part.all(m5))
        XCTAssertEqual(c.total!.after, 7, accuracy: 1e-9)
    }

    func testCompareApps() {
        let a = AppRecord(key: "x", name: "X", state: 2, cpuW: 0.1, gpuW: 0.2)
        let b = AppRecord(key: "x", name: "X", state: 2, cpuW: 0.1, gpuW: 2.2)
        let rows = (0..<16).map { i in row(100 + Double(i) * 30, 30, total: i < 8 ? 5 : 7, apps: [i < 8 ? a : b]) }
        let c = Attribution.compare(base: 70...310, after: 310...550, rows: rows, parts: Part.all(m5))
        XCTAssertEqual(c.gpu.items.first?.delta ?? 0, 2, accuracy: 1e-9)
        XCTAssertTrue(Attribution.explain(c).zh.contains("X（+2.00 W）"), Attribution.explain(c).zh)
    }
}

final class FindingsTests: XCTestCase {
    func base() -> FindingInputs {
        var x = FindingInputs()
        x.batteryWh7d = 60; x.batteryS7d = 36_000         // 平均 6 W
        x.fullWh = 53.8; x.conversionLossRatio = 0.39
        return x
    }
    func app(_ k: String, wh: Double, s: Double, wakes: Double = 0) -> FindingInputs.App {
        .init(key: k, name: k, viaResponsibility: false, bgWh: wh, bgActiveS: s, cpuWh: wh, gpuWh: 0, wakeN: wakes * s, wakeS: s, days: [], topExe: nil)
    }

    func testThresholds() {
        var x = base()
        x.apps = [app("com.a.longtail", wh: 0.75, s: 10_800),     // 0.25 W × 3 小时：列出
                  app("com.a.spike", wh: 0.75, s: 900),           // 3 W × 15 分钟：时长不够
                  app("com.a.short", wh: 0.33, s: 2400),          // 0.5 W × 40 分钟：能量不够
                  app("com.a.waker", wh: 1.0, s: 7200, wakes: 50)]
        let f = Findings.evaluate(x)
        XCTAssertEqual(Set(f.map(\.id)), ["app:com.a.longtail", "app:com.a.waker"])
        XCTAssertNotNil(f.first { $0.id == "app:com.a.waker" }?.note)
        XCTAssertNil(f.first { $0.id == "app:com.a.longtail" }?.note)
        // 0.75 Wh × 1.39 ÷ 6 W = 10.4 分钟
        XCTAssertEqual(f.first { $0.id == "app:com.a.longtail" }!.minutes!, 0.75 * 1.39 / 6 * 60, accuracy: 1e-9)
        x.ignores = ["com.a.waker"]
        XCTAssertEqual(Findings.evaluate(x).map(\.id), ["app:com.a.longtail"])
    }

    func testBasicModeAndColdStart() {
        var x = base()
        x.basicMode = true
        x.apps = [app("com.a.longtail", wh: 5, s: 20_000)]
        x.usbWh = 1
        XCTAssertEqual(Findings.evaluate(x).map(\.id), ["usb"])
        x = FindingInputs()
        x.apps = [app("com.a.longtail", wh: 5, s: 20_000)]
        XCTAssertNil(Findings.evaluate(x).first?.minutes)            // 用电池不足 1 小时：不换算续航
    }

    func testBrightnessNeedsBothBuckets() {
        var x = base()
        x.screenS = 7200; x.brightS = 0.8 * 7200
        let f = Findings.evaluate(x).first { $0.kind == .brightness }!
        XCTAssertEqual(f.wh, 0); XCTAssertNil(f.minutes)
        x.idleScreenS = 2400
        let g = Findings.evaluate(x).first { $0.kind == .idleScreen }!
        XCTAssertNil(g.minutes)
    }

    func testSleep() {
        var x = base()
        x.sleepHours = 8; x.sleepWh = 53.8 * 0.14; x.darkWakes = 11
        let f = Findings.evaluate(x).first { $0.kind == .sleep }!
        XCTAssertTrue(f.title.zh.contains("1.8%"), f.title.zh); XCTAssertTrue(f.title.en.contains("1.8%"), f.title.en)
        XCTAssertTrue(f.advice.zh.contains("11 次")); XCTAssertTrue(f.advice.en.contains("11 times"))
    }

    func testSummarizeBaseline() {
        var x = base()
        x.batteryS24h = 7200
        x.screenS = 3600; x.brightS = 0.49 * 3600
        x.idleScreenS = 420
        x.sleepHours = 7.2; x.sleepWh = 53.8 * 0.036
        x.apps = [
            app("sys:systemstats", wh: 0.25, s: 5000),            // 系统进程不进最高后台 App
            app("com.apple.WindowServer", wh: 0.22, s: 3000),     // WindowServer 也是系统进程
            app("com.ignored.app", wh: 0.20, s: 2400),            // 已忽略的不展示
            app("com.user.codex", wh: 0.12, s: 1200),
            app("com.user.tiny", wh: 0.005, s: 60),               // 小于 0.01 Wh 忽略
        ]
        x.ignores = ["com.ignored.app"]
        let s = Findings.summarize(x)
        XCTAssertEqual(s.batteryS24h, 7200)
        XCTAssertEqual(s.avgBrightnessPct!, 49, accuracy: 1e-6)
        XCTAssertEqual(s.idleScreenS, 420)
        XCTAssertEqual(s.topApp, .init(name: "com.user.codex", wh: 0.12, activeS: 1200))
        XCTAssertEqual(s.sleepPctPerHour!, 0.5, accuracy: 1e-6)

        x.basicMode = true
        let sb = Findings.summarize(x)
        XCTAssertNil(sb.avgBrightnessPct)
        XCTAssertNil(sb.topApp)
        XCTAssertEqual(sb.idleScreenS, 0)
        XCTAssertEqual(sb.sleepPctPerHour!, 0.5, accuracy: 1e-6)   // 基础模式仍保留睡眠统计
    }
}
