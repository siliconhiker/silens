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
        XCTAssertEqual(Breakdown.split(smc: s, usb: 0, profile: m5)?.total, 6.026)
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

final class ApportionTests: XCTestCase {
    func id(_ k: String) -> Identity { Identity(key: AppKey(k), name: k, exe: k, viaResponsibility: false) }
    func proc(_ k: String, p: Double = 0, e: Double = 0, pJ: Double = 0, eJ: Double = 0) -> ProcDelta {
        ProcDelta(identity: id(k), pSeconds: p, eSeconds: e, pJoules: pJ, eJoules: eJ, idleWakeups: 0)
    }

    func conserved(_ x: Apportion.Input, _ o: Apportion.Output) {
        let apps = o.apps.values.reduce(0) { $0 + $1.totalW }
        XCTAssertEqual(apps + o.unattributedTotal + o.idleTotal, x.rails.values.reduce(0, +), accuracy: 1e-9)
    }

    /// 同一路上不对等的竞争：按内核能量分，不是按时间、也不是均分
    func testWeightsByKernelEnergy() {
        let x = Apportion.Input(dt: 30, rails: [.cpuP: 10.1], baselines: [.cpuP: 0.1], busyP: 100, busyE: 0,
                                procs: [proc("big", p: 90, pJ: 270), proc("small", p: 10, pJ: 6)], gpu: [], gpuPeakWatts: nil)
        let o = Apportion.run(x)
        XCTAssertEqual(o.apps[AppKey("big")]!.cpuW / o.apps[AppKey("small")]!.cpuW, 270 / 6, accuracy: 1e-6)
        XCTAssertEqual(o.idle[.cpuP]!, 0.1, accuracy: 1e-9)
        conserved(x, o)
    }

    /// 读不到的进程占了 90% 的忙碌时间：它们的份额进“系统和读不到的进程”，不转嫁给旁观者
    func testUnreadableNotTransferred() {
        let solo = Apportion.Input(dt: 30, rails: [.cpuP: 0.4], baselines: [.cpuP: 0], busyP: 3, busyE: 0,
                                   procs: [proc("bystander", p: 3, pJ: 18)], gpu: [], gpuPeakWatts: nil)
        let busy = Apportion.Input(dt: 30, rails: [.cpuP: 4.2], baselines: [.cpuP: 0], busyP: 30, busyE: 0,
                                   procs: [proc("bystander", p: 3, pJ: 18)], gpu: [], gpuPeakWatts: nil)
        let a = Apportion.run(solo).apps[AppKey("bystander")]!.cpuW
        let o = Apportion.run(busy)
        XCTAssertLessThan(o.apps[AppKey("bystander")]!.cpuW, a * 1.3)
        XCTAssertGreaterThan(o.unattributed[.cpuP]!, 3.5)
        conserved(busy, o)
        // 读不到的份额从 0 到 100%，旁观者的估算单调不增
        var last = Double.infinity
        for f in stride(from: 0.0, through: 0.99, by: 0.1) {
            let x = Apportion.Input(dt: 30, rails: [.cpuP: 4], baselines: [.cpuP: 0], busyP: 3 / (1 - f), busyE: 0,
                                    procs: [proc("bystander", p: 3, pJ: 18)], gpu: [], gpuPeakWatts: nil)
            let w = Apportion.run(x).apps[AppKey("bystander")]?.cpuW ?? 0
            XCTAssertLessThanOrEqual(w, last + 1e-9); last = w
        }
    }

    /// 簇几乎空闲时不分摊；封顶生效
    func testLowLoadAndCap() {
        let idle = Apportion.Input(dt: 30, rails: [.cpuP: 0.5], baselines: [.cpuP: 0.2], busyP: 0.1, busyE: 0,
                                   procs: [proc("a", p: 0.1, pJ: 0.1)], gpu: [], gpuPeakWatts: nil)
        let o = Apportion.run(idle)
        XCTAssertNil(o.apps[AppKey("a")])
        XCTAssertEqual(o.unattributed[.cpuP]!, 0.3, accuracy: 1e-9)
        XCTAssertEqual(o.isIdle[.cpuP], true)
        let cap = Apportion.Input(dt: 30, rails: [.cpuP: 3.2], baselines: [.cpuP: 0.2], busyP: 0.6, busyE: 0,
                                  procs: [proc("a", p: 0.6, pJ: 3)], gpu: [], gpuPeakWatts: nil)
        let c = Apportion.run(cap)
        XCTAssertEqual(c.apps[AppKey("a")]!.cpuW, 3.0 / 30 * 1.5, accuracy: 1e-9)
        conserved(cap, c)
    }

    /// 缓存按 P、E 已分到的比例分，“系统和读不到的进程”也参与
    func testSharedIncludesUnattributed() {
        let x = Apportion.Input(dt: 30, rails: [.cpuP: 4, .cpuE: 0.5, .cpuShared: 1.0], baselines: [:], busyP: 30, busyE: 15,
                                procs: [proc("light", e: 15, eJ: 15)], gpu: [], gpuPeakWatts: nil)
        let o = Apportion.run(x)
        // P 核全是读不到的进程（root 负载），缓存的大部分应记到系统，不给只跑 E 核的轻载 App
        XCTAssertLessThan(o.apps[AppKey("light")]!.cpuW, 0.5 + 0.2)
        conserved(x, o)
    }

    func testGPU() {
        func g(_ k: String, _ s: Double) -> GPUDelta { GPUDelta(identity: id(k), seconds: s, otherUser: false) }
        let x = Apportion.Input(dt: 30, rails: [.gpu: 4.8], baselines: [.gpu: 0.8], busyP: 0, busyE: 0, procs: [],
                                gpu: [g("a", 16), g("b", 4)], gpuPeakWatts: 14.3)
        let o = Apportion.run(x)
        XCTAssertEqual(o.apps[AppKey("a")]!.gpuW / o.apps[AppKey("b")]!.gpuW, 4, accuracy: 1e-9)
        conserved(x, o)
        // 退出的大户：剩下的客户端只占 0.6 秒，封顶 = 14.3 × 1.2 × 0.02
        let gone = Apportion.Input(dt: 30, rails: [.gpu: 8.8], baselines: [.gpu: 0.8], busyP: 0, busyE: 0, procs: [], gpu: [g("tiny", 0.6)], gpuPeakWatts: 14.3)
        let o2 = Apportion.run(gone)
        XCTAssertEqual(o2.apps[AppKey("tiny")]!.gpuW, 14.3 * 1.2 * 0.02, accuracy: 1e-9)
        conserved(gone, o2)
        // 不到 1% 不分
        let quiet = Apportion.Input(dt: 30, rails: [.gpu: 1.0], baselines: [.gpu: 0.8], busyP: 0, busyE: 0, procs: [], gpu: [g("x", 0.1)], gpuPeakWatts: 14.3)
        XCTAssertNil(Apportion.run(quiet).apps[AppKey("x")])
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
        XCTAssertTrue(Attribution.explain(c).contains("X（+2.00 W）"), Attribution.explain(c))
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
        XCTAssertTrue(f.title.contains("1.8%"), f.title)
        XCTAssertTrue(f.advice.contains("11 次"))
    }
}
