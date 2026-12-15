import Foundation
import XCTest
@testable import SiLensCore

/// 0.3 加的芯片配置字段：两份内置配置都能读出来，文案里没有看板的模板和标签，liveNotes 只用表里的变量
final class ChipFieldsTests: XCTestCase {
    let chips = ChipRegistry.loadAll()

    func testBothChipsDecodeNewFields() throws {
        for id in ["t8142", "t8103"] {
            let p = try XCTUnwrap(chips.first { $0.id == id }, id)
            XCTAssertEqual(p.clpc?.first?.ids.count, 6, id)
            XCTAssertEqual(Set(p.temperature?.keys ?? [:].keys), ["cpuP", "cpuE", "gpu", "ane", "skin", "palm", "battery"], id)
            XCTAssertEqual(Set(p.floorDefaults?.keys ?? [:].keys), ["cpu_p", "cpu_e", "sram", "gpu", "rest", "dram"], id)
            XCTAssertNotNil(p.peaks?["ipcP"], id); XCTAssertNotNil(p.peaks?["aneModelW"], id)
            XCTAssertNotNil(p.restBaseWatts, id); XCTAssertNotNil(p.batteryRatedWh, id)
            XCTAssertNotNil(p.ui?.memBandwidthGBs, id); XCTAssertEqual(p.ui?.ipcWidth?.count, 2, id)
            XCTAssertFalse(p.liveNotes?.isEmpty ?? true, id)
        }
        XCTAssertEqual(chips.first { $0.id == "t8142" }?.clpc?.first?.ids["cpu"], 0x1043708744)
    }

    /// 所有给人看的文字字段
    private func texts(_ p: ChipProfile) -> [String] {
        var t = [p.notes.rest, p.notes.off, p.notes.total] + [p.notes.mainSub, p.notes.restSub, p.notes.outsideSub, p.notes.offSub,
                                                               p.notes.restEn, p.notes.offEn, p.notes.totalEn].compactMap { $0 }
        for b in p.blocks { t += [b.name] + [b.note, b.nameEn, b.noteEn].compactMap { $0 } }
        for n in (p.keyNotes ?? [:]).values { t += [n.label, n.note] + [n.labelEn, n.noteEn].compactMap { $0 } }
        for n in p.liveNotes ?? [] {
            t += [n.title] + [n.titleEn].compactMap { $0 }
            for i in (n.lead.map { [$0] } ?? []) + n.items { t += [i.text] + [i.textEn, i.elseText, i.elseTextEn].compactMap { $0 } }
        }
        return t
    }

    func testNoTemplatesOrTags() {
        for p in chips where ["t8142", "t8103"].contains(p.id) {
            for s in texts(p) {
                for bad in ["{{", "}}", "[[", "]]", "<", ">"] { XCTAssertFalse(s.contains(bad), "\(p.id): \(bad) in \(s.prefix(60))") }
            }
        }
    }

    func testLiveNoteVariablesKnown() {
        for p in chips {
            for n in p.liveNotes ?? [] {
                for i in (n.lead.map { [$0] } ?? []) + n.items {
                    for s in [i.text] + [i.textEn, i.elseText, i.elseTextEn].compactMap({ $0 }) {
                        for v in LiveText.names(in: s) { XCTAssertTrue(LiveText.variables.contains(v), "\(p.id): {\(v)}") }
                    }
                }
            }
        }
    }

    func testLiveTextFill() {
        XCTAssertEqual(LiveText.fill("约 {rest|2} W，{n_other_rails} 路", ["rest": 1.234, "n_other_rails": 19]), "约 1.23 W，19 路")
        XCTAssertNil(LiveText.fill("约 {rest|2} W", [:]))
        let item = ChipProfile.LiveItem(text: "PMP {pmp_sum|2} W", textEn: "PMP {pmp_sum|2} W", elseText: "约 0.5 W", elseTextEn: "about 0.5 W")
        XCTAssertEqual(LiveText.render(item, english: false, [:]), "约 0.5 W")
        XCTAssertEqual(LiveText.render(item, english: true, ["pmp_sum": 0.512]), "PMP 0.51 W")
        XCTAssertNil(LiveText.render(ChipProfile.LiveItem(text: "{base|2}"), english: false, [:]))
    }

    func testThermalCluster() {
        // 第一档是 IDLE；忙碌 50%，一半时间 1000 MHz、一半 2000 MHz -> 平均 1.5 GHz，最高档 2 GHz
        let c = Thermal.cluster([("IDLE", 10), ("V0", 5), ("V1", 5)], tableMHz: [1000, 2000])
        XCTAssertEqual(c.busy!, 0.5, accuracy: 1e-9); XCTAssertEqual(c.ghz!, 1.5, accuracy: 1e-9); XCTAssertEqual(c.cap!, 2.0)
        // 几乎没在跑时不给频率；档位数对不上时只给忙碌
        XCTAssertNil(Thermal.cluster([("IDLE", 100), ("V0", 1)], tableMHz: [1000]).ghz)
        XCTAssertNil(Thermal.cluster([("IDLE", 1), ("V0", 1)], tableMHz: [1000, 2000]).ghz)
        // 不到运行时间 2% 的档位不算“用到的最高档”
        XCTAssertEqual(Thermal.cluster([("IDLE", 0), ("V0", 99), ("V1", 1)], tableMHz: [1000, 2000]).cap, 1.0)
    }

    func testTemperaturePickM1Suffix() {
        let g = ChipProfile.TempGroup(pattern: "Tp.*", keys: nil, preferSuffix: "a", fallbackKeys: nil, hidProduct: nil)
        let v = Thermal.pick(g, smc: ["Tp0a": 40, "Tp0z": 55, "Tp1a": 42, "Tp1b": 60, "Tx00": 99]) { nil }
        XCTAssertEqual(v, ["Tp0a": 40, "Tp1a": 42])
        // M5 没有 *z，就全取
        XCTAssertEqual(Thermal.pick(g, smc: ["Tp00": 40, "Tp0C": 45, "Tp0a": 0.5]) { nil }, ["Tp00": 40, "Tp0C": 45])
        let palm = ChipProfile.TempGroup(pattern: nil, keys: ["Ts0P"], preferSuffix: nil, fallbackKeys: ["TPSP"], hidProduct: nil)
        XCTAssertEqual(Thermal.pick(palm, smc: ["TPSP": 30]) { nil }, ["TPSP": 30])
    }
}

final class SystemStatsTests: XCTestCase {
    func testMemorySpeculativeOnce() {
        // free_count 1000 里有 200 页推测读入，external 3000 也含这 200 页
        let c = SystemStats.VMCounts(free: 1000, speculative: 200, internalPages: 5000, external: 3000, purgeable: 100, wired: 700, compressor: 400)
        let m = SystemStats.memory(c, pageSize: 1_073_741_824)          // 每页 1 GB，好算
        XCTAssertEqual(m.free, 800); XCTAssertEqual(m.app, 4900); XCTAssertEqual(m.cached, 3100)
        XCTAssertEqual(m.available, 3900); XCTAssertEqual(m.used, 6000)
        // 五段之和 = free + cached + app + wired + compressed，推测页只算一次（在 external 里）
        XCTAssertEqual(m.app + m.wired + m.compressed + m.cached + m.free, 4900 + 700 + 400 + 3100 + 800)
    }

    func testNetWrapAndFilter() {
        XCTAssertEqual(SystemStats.delta32(0x100, 0xFFFF_FF00), 512)
        XCTAssertTrue(SystemStats.isCounted(interface: "en0"))
        for n in ["lo0", "utun0", "awdl0", "llw0", "bridge0"] { XCTAssertFalse(SystemStats.isCounted(interface: n)) }
        let d = SystemStats.netDelta(["en0": (rx: 0x100, tx: 10), "en5": (rx: 5, tx: 5)], ["en0": (rx: 0xFFFF_FF00, tx: 4)])
        XCTAssertEqual(d.rx, 512); XCTAssertEqual(d.tx, 6)
    }
}

final class PowerSegmentsTests: XCTestCase {
    let m5 = ChipRegistry.loadAll().first { $0.id == "t8142" }!
    let fl = ["cpu_p": 0.03, "cpu_e": 0.04, "sram": 0.015, "gpu": 0.01, "dram": 0.07, "rest": 1.34]

    func input(src: Int, usb: Double = 0, acIn: Double? = nil) -> PowerSegments.Input {
        // 主轨 = 各路 + 主轨其余；整机 = 主轨 + USB + 其他
        let blocks = ["cpu_p": 1.2, "cpu_e": 0.3, "sram": 0.2, "gpu": 0.5, "dram": 0.4]
        let main = blocks.values.reduce(0, +) + 0.1 + 1.8
        return .init(total: main + usb + 2.0, blocks: blocks, railsOther: 0.1, rest: 1.8, off: 2.0, usb: usb, acIn: acIn, src: src)
    }

    func testThreeSegmentsSumToTotal() {
        for (src, usb, ac) in [(0, 0.0, nil), (1, 1.5, nil), (2, 0.0, 40.0)] as [(Int, Double, Double?)] {
            let i = input(src: src, usb: usb, acIn: ac)
            let o = PowerSegments.split(i, floors: fl, profile: m5)
            XCTAssertEqual(o.base + o.load + o.external, i.total, accuracy: 1e-9, "src \(src)")
            XCTAssertLessThanOrEqual(o.usbLoss + o.acLoss, i.off + 1e-12)
            XCTAssertGreaterThanOrEqual(o.screen, 0)
        }
        // 用电池：没有损耗
        let b = PowerSegments.split(input(src: 0), floors: fl, profile: m5)
        XCTAssertEqual(b.acLoss, 0); XCTAssertEqual(b.screen, 2.0)
        // 充电：按适配器输入估算
        let c = PowerSegments.split(input(src: 2, acIn: 30), floors: fl, profile: m5)
        XCTAssertEqual(c.acLoss, 0.07 * (30 - 6), accuracy: 1e-9)
    }
}

final class GroupsSummaryTests: XCTestCase {
    func testKernelGoesToRest() {
        typealias G = GroupsSummary.Group
        let gs = [G(key: "a", name: "A", visible: true, cpuPct: 50, gpuPct: 10, aneW: 0, instructions: 3e9, cycles: 1e9, pInstructions: 2e9, pCycles: 5e8, idleWakeupsPerSec: 20),
                  G(key: "b", name: "B", visible: false, cpuPct: 30, gpuPct: 0, aneW: 0.1, instructions: 1e6, cycles: 1e6, pInstructions: 0, pCycles: 0, idleWakeupsPerSec: 5)]
        let o = GroupsSummary.run(gs, totalCPUPct: 90)
        XCTAssertEqual(o.visible.cpuPct, 50); XCTAssertEqual(o.rest.cpuPct, 40); XCTAssertEqual(o.rest.groupsCPUPct, 30)
        XCTAssertEqual(o.visible.ipcP, 4); XCTAssertEqual(o.visible.ipcE, 2)
        XCTAssertNil(o.rest.ipcE)                                    // 周期太少
        XCTAssertEqual(o.visible.topKey, "a"); XCTAssertEqual(o.gpuPct, 10)
    }
}

final class ClassifyTests: XCTestCase {
    func app(cpu: Double = 100, peak: Double = 90, ps: Double? = 0.8, ipcP: Double? = 2.0, ipcE: Double? = 1.2,
             page: Double = 0, pins: Double = 0, sched: Double = 0) -> Classify.App {
        Classify.App(cpuPct: cpu, peakProcPct: peak, pShare: ps, ipc: nil, ipcP: ipcP, ipcE: ipcE, ghz: nil, pagewaitPct: page, pageinsPerSec: pins, schedWait: sched)
    }
    func label(_ v: Classify.Verdict) -> String { v.label.zh }

    func testRulesHitAndMiss() {
        XCTAssertEqual(label(Classify.app(app(peak: 70, ps: 0.14))), "压在 E 核")
        XCTAssertNotEqual(label(Classify.app(app(peak: 70, ps: 0.15))), "压在 E 核")
        XCTAssertEqual(label(Classify.app(app(ps: 0.5, ipcP: 0.9, ipcE: 0.8))), "疑似访存受限")
        XCTAssertNotEqual(label(Classify.app(app(ps: 0.5, ipcP: 1.0, ipcE: 0.8))), "疑似访存受限")
        XCTAssertEqual(label(Classify.app(app(cpu: 1.9, peak: 1))), "空闲")
        XCTAssertNotEqual(label(Classify.app(app(cpu: 2.0, peak: 1))), "空闲")
        XCTAssertEqual(label(Classify.app(app(page: 5.1))), "换页等待")
        XCTAssertEqual(label(Classify.app(app(pins: 51), memPressure: 2)), "换页等待")
        XCTAssertNotEqual(label(Classify.app(app(pins: 51), memPressure: 1)), "换页等待")
        XCTAssertEqual(label(Classify.app(app(sched: 0.31))), "排队等核")
        XCTAssertNotEqual(label(Classify.app(app(cpu: 20, sched: 0.31))), "排队等核")
        XCTAssertEqual(label(Classify.app(app(cpu: 79, peak: 39))), "轻载")
        XCTAssertNotEqual(label(Classify.app(app(cpu: 80, peak: 39))), "轻载")
        XCTAssertEqual(label(Classify.app(app(ipcP: 3.0))), "计算密集")
        XCTAssertEqual(label(Classify.app(app(ipcP: 1.3))), "低 IPC")
        XCTAssertEqual(label(Classify.app(app(ipcP: 2.0))), "混合")
        XCTAssertEqual(label(Classify.app(app(ipcP: nil))), "活跃")
        XCTAssertTrue(Classify.app(app(peak: 70, ps: 0.1), clampEGHz: 0.97).why.zh.contains("停用了整个 P 簇"))
    }

    func testSystemGroups() {
        // 系统行不走三条逐进程规则，用周期数之比当 P 核占比
        XCTAssertEqual(Classify.group(.init(cpuPct: 1, pCycleShare: nil, ipc: nil, ipcP: nil, ipcE: nil)).label.zh, "空闲")
        XCTAssertEqual(Classify.group(.init(cpuPct: 70, pCycleShare: 0.1, ipc: nil, ipcP: nil, ipcE: 1)).label.zh, "压在 E 核")
        XCTAssertEqual(Classify.group(.init(cpuPct: 39, pCycleShare: 0.6, ipc: nil, ipcP: 2, ipcE: nil)).label.zh, "轻载")
        XCTAssertEqual(Classify.group(.init(cpuPct: 50, pCycleShare: 0.6, ipc: nil, ipcP: 3.1, ipcE: nil)).label.zh, "计算密集")
        XCTAssertTrue(Classify.group(.init(cpuPct: 50, pCycleShare: 0.6, ipc: nil, ipcP: 3.1, ipcE: nil)).why.zh.hasSuffix("疑似访存受限"))
    }
}

final class GroupClassTests: XCTestCase {
    func testBoundaries() {
        XCTAssertEqual(GroupClass.of(uids: [0, 501], currentUID: 501), .user)
        XCTAssertEqual(GroupClass.of(uids: [502], currentUID: 501), .otherUser)
        XCTAssertEqual(GroupClass.of(uids: [500], currentUID: 501), .otherUser)
        XCTAssertEqual(GroupClass.of(uids: [499], currentUID: 501), .system)
        XCTAssertEqual(GroupClass.of(uids: [GroupClass.nobody], currentUID: 501), .system)
        XCTAssertEqual(GroupClass.of(uids: [502], currentUID: 501, names: ["WindowServer"]), .system)
        XCTAssertEqual(GroupClass.of(uids: [], currentUID: 501), .system)
    }

    /// 说明条的变量：按时长加权，读不到的量不进表，屏幕三项来自标定
    func testLiveVars() {
        var b = Breakdown(total: 8, main: 5, off: 3, usb: 0, ac: false, blocks: [1, 0.5, 0.2, 0.3], railsOther: 0.1, rest: 2)
        var p1 = PointRow(ts: 100, dt: 5, src: 0, b: b, usbLoss: 0, acLoss: 0, acIn: nil, bright: 0.5, builtinOn: true, externalOn: false)
        p1.diskRead = 1_048_576; p1.diskWrite = 0
        b.rest = 4
        var p2 = PointRow(ts: 115, dt: 15, src: 0, b: b, usbLoss: 0, acLoss: 0, acIn: nil, bright: 0.5, builtinOn: true, externalOn: false)
        p2.diskRead = 1_048_576; p2.diskWrite = 1_048_576
        let cal = ChipProfile.ScreenCalibration(date: "x", totalKey: "PSTR", points: [[0, 1], [1, 3]])
        let v = LiveText.vars(recent: [p1, p2], blockIDs: ["cpu_p", "cpu_e", "sram", "gpu"], screen: ScreenModel(calibration: cal, learned: ScreenCurve()), restBase: 1.5)
        XCTAssertEqual(v["rest"]!, 3.5, accuracy: 1e-9)            // (2×5 + 4×15) / 20
        XCTAssertEqual(v["rest_load"]!, 2, accuracy: 1e-9)
        XCTAssertEqual(v["soc"]!, 2.1, accuracy: 1e-9)
        XCTAssertEqual(v["io"]!, 1.75, accuracy: 1e-9)
        XCTAssertNil(v["net"]); XCTAssertNil(v["m_cpu"]); XCTAssertNil(v["ssd"])
        XCTAssertEqual(v["base"], 1); XCTAssertEqual(v["span"], 2)
        XCTAssertEqual(v["bright_delta"]!, 1, accuracy: 1e-9)
        XCTAssertNil(LiveText.render(.init(text: "网络 {net|1} MB/s"), english: false, v))
        XCTAssertEqual(LiveText.render(.init(text: "磁盘 {io|1} MB/s"), english: false, v), "磁盘 1.8 MB/s")
    }
}
