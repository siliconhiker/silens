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
