import XCTest
@testable import SiLensCore

/// 英文那一份不能漏写，也不能把中文原样留着
final class L10nTests: XCTestCase {
    func han(_ s: String) -> Bool { s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }

    func check(_ t: LocalizedText?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let t else { return }
        XCTAssertFalse(t.zh.isEmpty, what, file: file, line: line)
        XCTAssertFalse(t.en.isEmpty, what, file: file, line: line)
        XCTAssertFalse(han(t.en), "\(what): \(t.en)", file: file, line: line)
    }

    @MainActor func testAppInfoTables() {
        for (k, v) in AppInfo.system { check(v, k) }
        for (k, v) in AppInfo.dirHints { check(v, k) }
    }

    /// 悬停说明：和看板 showTip 同一套规则。iTerm 这一例对照用户截图
    func testAppCard() {
        let cat = AppInfo.category(name: "效率", type: "public.app-category.productivity")
        XCTAssertEqual(cat, L("效率", "Productivity"))
        XCTAssertEqual(AppInfo.category(name: nil, type: "public.app-category.developer-tools"), L("Developer tools", "Developer tools"))
        XCTAssertNil(AppInfo.category(name: nil, type: nil))

        let c = AppInfo.card(name: "iTerm", klass: .visible, procName: nil, nproc: 4, what: L("效率类应用", "Productivity app"),
                             category: cat, vendor: "GPL v2", bundleID: "com.googlecode.iterm2", path: "/Applications/iTerm.app",
                             source: AppInfo.srcBundle, home: "/Users/someone")
        XCTAssertEqual(c.zh, "iTerm\n用户可见 App · 4 个进程合并显示\n\n效率类应用\n\n类别：效率\n版权方：GPL v2\n包标识：com.googlecode.iterm2\n位置：/Applications/iTerm.app\n说明来源：App 自己的包信息")
        XCTAssertTrue(c.en.contains("App you can see · 4 processes shown together"))
        XCTAssertTrue(c.en.contains("Category: Productivity"))
        XCTAssertFalse(han(c.en))

        // 系统账户不写合并数；单进程不写；空字段整行不出；家目录换成 ~
        let s = AppInfo.card(name: "launchd", klass: .system, procName: nil, nproc: 3, what: nil, category: nil, vendor: nil, bundleID: nil,
                             path: nil, source: nil, home: "/Users/someone")
        XCTAssertEqual(s.zh, "launchd\n系统账户进程\n\n还没有查到说明")
        let b = AppInfo.card(name: "tool", klass: .background, procName: nil, nproc: 1, what: nil, category: nil, vendor: nil, bundleID: nil,
                             path: "/Users/someone/bin/tool", source: nil, home: "/Users/someone")
        XCTAssertEqual(b.zh, "tool\n当前用户后台进程\n\n还没有查到说明\n\n位置：~/bin/tool")
        // 前缀相同但不是家目录的不换
        let o = AppInfo.card(name: "x", klass: .background, procName: nil, nproc: 1, what: nil, category: nil, vendor: nil, bundleID: nil,
                             path: "/Users/someone2/x", source: nil, home: "/Users/someone")
        XCTAssertTrue(o.zh.hasSuffix("位置：/Users/someone2/x"))
    }

    func testFindingsAllRules() {
        var x = FindingInputs()
        x.apps = [
            .init(key: "com.a.x", name: "X", viaResponsibility: false, bgWh: 2, bgActiveS: 7200, cpuWh: 0.5, gpuWh: 1.5, wakeN: 72_000, wakeS: 7200,
                  days: [(1, 3600), (1, 3600), (1, 3600)], topExe: "x"),
            .init(key: "com.a.y", name: "Y", viaResponsibility: true, bgWh: 2, bgActiveS: 7200, cpuWh: 2, gpuWh: 0, wakeN: 0, wakeS: 0, days: [], topExe: "yh"),
            .init(key: "com.apple.Terminal", name: "Terminal", viaResponsibility: false, bgWh: 2, bgActiveS: 7200, cpuWh: 2, gpuWh: 0, wakeN: 0, wakeS: 0, days: [], topExe: "make"),
            .init(key: "bin:foo", name: "foo", viaResponsibility: false, bgWh: 2, bgActiveS: 7200, cpuWh: 2, gpuWh: 0, wakeN: 0, wakeS: 0, days: [], topExe: nil),
        ]
        x.glassS = 3600; x.glassWh = 1; x.glassSavingRatio = 0.3
        x.idleScreenS = 3600; x.idleScreenWh = 1; x.hasScreenCurve = true; x.screenAtZero = 0.9
        x.screenS = 3600; x.brightS = 3000; x.save50Wh = 1
        x.otherExS = 3600; x.otherExWh = 1; x.usbWh = 1
        x.sleepHours = 10; x.sleepWh = 10; x.fullWh = 50; x.darkWakes = 4
        x.batteryWh7d = 50; x.batteryS7d = 36_000
        let f = Findings.evaluate(x)
        XCTAssertEqual(f.count, 10, f.map(\.id).joined(separator: ","))
        for a in f { check(a.title, a.id); check(a.advice, a.id); check(a.note, a.id) }
    }

    func testExplain() {
        let i = Comparison.Item(id: "gpu", name: L("显卡", "GPU"), base: 1, after: 3)
        let c = Comparison(base: 0...1, after: 1...2, total: (5, 8), parts: [i], bright: (0.3, 0.6), usb: (0, 1),
                           cpu: .init(items: [.init(id: "a", name: .or("A", nil), base: 0, after: 1)], n: (1, 1)),
                           gpu: .init(items: [.init(id: "b", name: .or("B", nil), base: 0, after: 2)], n: (1, 1)))
        let t = Attribution.explain(c)
        check(t, "explain")
        XCTAssertTrue(t.en.contains("GPU +2.00 W") && t.zh.contains("显卡 +2.00 W"), t.en)
    }

    func testGroupDisplayNames() {
        check(GroupKeyer.displayName(key: "sys:other-user"), "other-user")
        XCTAssertEqual(GroupKeyer.displayName(key: "cid:42")?.en, "Unknown app group #42")
        XCTAssertNil(GroupKeyer.displayName(key: "com.apple.Safari"))
    }
}

extension L10nTests {
    /// 两份内置芯片配置：各块、说明、键标注都要有英文
    func testChipProfilesHaveEnglish() throws {
        for id in ["t8142", "t8103"] {
            let p = try XCTUnwrap(ChipRegistry.loadAll().first { $0.id == id }, id)
            for b in p.blocks { XCTAssertNotNil(b.nameEn, "\(id).\(b.id)"); check(b.title, b.id); check(b.help, b.id) }
            for t in [p.notes.restT, p.notes.offT, p.notes.totalT] { XCTAssertNotEqual(t.zh, t.en, id); check(t, id) }
            for (k, n) in p.keyNotes ?? [:] { XCTAssertNotNil(n.noteEn, "\(id).\(k)"); check(n.title, k); check(n.help, k) }
        }
    }
}
