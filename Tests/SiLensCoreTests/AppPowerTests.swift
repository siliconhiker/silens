import XCTest
import SQLite3
@testable import SiLensCore

final class AppPowerTests: XCTestCase {
    typealias G = AppPower.Group
    let zeroFloors: [AppPower.Rail: Double] = [.cpuP: 0, .cpuE: 0, .sram: 0, .gpu: 0]

    func conserved(_ o: AppPower.Output, file: StaticString = #filePath, line: UInt = #line) {
        let listed = o.shares.values.reduce(0) { $0 + $1.totalW }
        let floor = o.floor.values.reduce(0, +)
        XCTAssertEqual(listed + o.unlisted + floor, o.rails, accuracy: 1e-9, file: file, line: line)
        for s in o.shares.values { XCTAssertTrue(s.cpuW >= 0 && s.gpuW >= 0 && s.aneW >= 0 && s.totalW.isFinite, file: file, line: line) }
        XCTAssertTrue(o.unlisted >= 0 && o.k.isFinite && o.kGPU.isFinite, file: file, line: line)
    }

    func testAllZeroNoNaN() {
        let o = AppPower.run(.init(dt: 0, watts: [:], floors: [:], busyP: 0, busyE: 0, groups: [G(id: "a", cpuW: 0, gpuW: 0, aneW: 0, pTime: 0, eTime: 0, gpuTime: 0)]))
        conserved(o); XCTAssertEqual(o.unlisted, 0)
    }

    func testCLPCDenominatorLeavesKernelShare() {
        // CLPC 说 CPU 1.0 W，应用组只记了 0.6 W -> 动态部分的 0.4 / 1.0 进未列出
        let i = AppPower.Input(dt: 30, watts: [.cpuP: 0.5, .cpuE: 0.6, .sram: 0.2, .gpu: 0.2],
                               floors: [.cpuP: 0.05, .cpuE: 0.05, .sram: 0.05, .gpu: 0.05], busyP: 10, busyE: 20,
                               clpcCPU: 1.0, clpcGPU: 0.1, gpuBusy: 0.3,
                               groups: [G(id: "a", cpuW: 0.4, gpuW: 0.05, aneW: 0, pTime: 6, eTime: 6, gpuTime: 9),
                                        G(id: "b", cpuW: 0.2, gpuW: 0, aneW: 0, pTime: 2, eTime: 10, gpuTime: 0)])
        let o = AppPower.run(i)
        conserved(o)
        XCTAssertEqual(o.k, 1.15, accuracy: 1e-9)          // 动态 0.45 + 0.55 + 0.15，分母 max(0.6, 1.0)
        XCTAssertFalse(o.cappedCPU)
        XCTAssertEqual(o.shares["a"]!.cpuW, 0.46, accuracy: 1e-9)
        XCTAssertEqual(o.shares["b"]!.cpuW, 0.23, accuracy: 1e-9)
        // GPU：0.15 W 动态，分母 max(0.05, 0.1) = 0.1 -> k_gpu 1.5（正好不超），a 分到 0.075
        XCTAssertEqual(o.shares["a"]!.gpuW, 0.075, accuracy: 1e-9)
        XCTAssertEqual(o.unlisted, 1.15 - 0.69 + 0.15 - 0.075, accuracy: 1e-9)
    }

    func testPureANENotSwallowed() {
        // CPU 几乎全闲，ANE 5 W，P 核那一路 5 W
        let g = [G(id: "ml", cpuW: 0.01, gpuW: 0, aneW: 5, pTime: 0.01, eTime: 0.01, gpuTime: 0)]
        let o = AppPower.run(.init(dt: 30, watts: [.cpuP: 5, .cpuE: 0.05, .sram: 0.1, .gpu: 0], floors: zeroFloors,
                                   busyP: 0.05, busyE: 0.1, clpcCPU: 0.02, clpcANE: 5, groups: g))
        conserved(o)
        XCTAssertFalse(o.cpuIdle)
        XCTAssertGreaterThan(o.shares["ml"]!.aneW, 4)
        // 同样的 CPU 忙碌、没有 ANE：全进未列出
        let o2 = AppPower.run(.init(dt: 30, watts: [.cpuP: 0.2, .cpuE: 0.05, .sram: 0.1, .gpu: 0], floors: zeroFloors,
                                    busyP: 0.05, busyE: 0.1, clpcCPU: 0.02, clpcANE: 0,
                                    groups: [G(id: "x", cpuW: 0.01, gpuW: 0, aneW: 0, pTime: 0.01, eTime: 0.01, gpuTime: 0)]))
        conserved(o2)
        XCTAssertTrue(o2.cpuIdle); XCTAssertEqual(o2.shares["x"]!.totalW, 0); XCTAssertEqual(o2.unlisted, 0.35, accuracy: 1e-9)
    }

    func testNoCLPCHoldsBackPerCluster() {
        // App 跑满 1 个 P 核（30 s），内核占 1 个 E 核（30 s，不在任何应用组）
        let g = [G(id: "app", cpuW: 3, gpuW: 0, aneW: 0, pTime: 30, eTime: 0, gpuTime: 0)]
        let o = AppPower.run(.init(dt: 30, watts: [.cpuP: 3, .cpuE: 0.3, .sram: 0.3, .gpu: 0], floors: zeroFloors,
                                   busyP: 30, busyE: 30, groups: g))
        conserved(o)
        // E 核那一路全扣留、缓存按比例扣 0.3 × 0.3/3.3；P 核不被砍
        let holdS = 0.3 * 0.3 / 3.3
        XCTAssertEqual(o.shares["app"]!.cpuW, 3 + 0.3 - holdS, accuracy: 1e-9)
        // 反过来：内核在 P 核，小进程在 E 核 -> P 核功率不落到 E 核进程上
        let g2 = [G(id: "small", cpuW: 0.1, gpuW: 0, aneW: 0, pTime: 0, eTime: 30, gpuTime: 0)]
        let o2 = AppPower.run(.init(dt: 30, watts: [.cpuP: 3, .cpuE: 0.3, .sram: 0.3, .gpu: 0], floors: zeroFloors,
                                    busyP: 30, busyE: 30, groups: g2))
        conserved(o2)
        XCTAssertLessThan(o2.shares["small"]!.cpuW, 0.3 + 0.3)
        XCTAssertGreaterThan(o2.unlisted, 3 - 1e-9)
        // Σtp == 0 且 busyP == 0
        let o3 = AppPower.run(.init(dt: 30, watts: [.cpuP: 0.1, .cpuE: 0.3, .sram: 0.1, .gpu: 0], floors: zeroFloors,
                                    busyP: 0, busyE: 30, groups: g2))
        conserved(o3)
    }

    func testCapsStopDriftTransfer() {
        // 模型值接近 0，电源轨有 0.15 W 漂移：k 封顶，超出部分进未列出
        let g = [G(id: "tiny", cpuW: 0.001, gpuW: 0.03, aneW: 0, pTime: 1, eTime: 1, gpuTime: 9)]
        let o = AppPower.run(.init(dt: 30, watts: [.cpuP: 0.15, .cpuE: 0, .sram: 0, .gpu: 0.15], floors: zeroFloors,
                                   busyP: 1, busyE: 1, clpcCPU: 0.001, gpuBusy: 0.3, gpuPeakWatts: 14.3, groups: g))
        conserved(o)
        XCTAssertEqual(o.shares["tiny"]!.cpuW, 0.0015, accuracy: 1e-9)
        // GPU：30% 时间、模型 0.03 W：峰值封顶 14.3×1.2×0.3 拦不住，比例封顶拦住
        XCTAssertEqual(o.shares["tiny"]!.gpuW, 0.045, accuracy: 1e-9)
        XCTAssertTrue(o.cappedCPU && o.cappedGPU)
    }

    func testUnlistedGroupsCountInDenominator() {
        let g = [G(id: "me", cpuW: 1, gpuW: 0, aneW: 0, pTime: 10, eTime: 0, gpuTime: 0),
                 G(id: "other-user", listed: false, cpuW: 1, gpuW: 0, aneW: 0, pTime: 10, eTime: 0, gpuTime: 0)]
        let o = AppPower.run(.init(dt: 30, watts: [.cpuP: 2, .cpuE: 0, .sram: 0, .gpu: 0], floors: zeroFloors,
                                   busyP: 20, busyE: 0, clpcCPU: 2, groups: g))
        conserved(o)
        XCTAssertNil(o.shares["other-user"])
        XCTAssertEqual(o.shares["me"]!.cpuW, 1, accuracy: 1e-9); XCTAssertEqual(o.unlisted, 1, accuracy: 1e-9)
    }

    func testFloorSplit() {
        let o = AppPower.run(.init(dt: 30, watts: [.cpuP: 0.02, .cpuE: 0.5, .sram: 0, .gpu: 0], floors: [.cpuP: 0.03, .cpuE: 0.04],
                                   busyP: 0, busyE: 10, clpcCPU: 0.5,
                                   groups: [G(id: "a", cpuW: 0.5, gpuW: 0, aneW: 0, pTime: 0, eTime: 10, gpuTime: 0)]))
        conserved(o)
        XCTAssertEqual(o.floor[.cpuP], 0.02); XCTAssertEqual(o.floor[.cpuE], 0.04)
    }
}

final class CoalitionTrackerTests: XCTestCase {
    func u(_ cpu: Double) -> CoalitionUsage { var x = CoalitionUsage.zero; x.cpuTime = cpu; x.energyJ = cpu; return x }

    func testBaselineAndNewGroups() {
        var t = CoalitionTracker()
        XCTAssertNil(t.feed([1: u(100), 5: u(50)]))                         // 第一次只记基线
        let d = t.feed([1: u(103), 5: u(49), 7: u(2), 3: u(9)])!
        XCTAssertEqual(d[1]?.cpuTime, 3)                                     // 连续
        XCTAssertEqual(d[5]?.cpuTime, 0)                                     // 回退取 0
        XCTAssertEqual(d[7]?.cpuTime, 2)                                     // 新建的组从 0 计
        XCTAssertNil(d[3])                                                   // id 不大却没见过：只记基线
        t.dropBaseline()
        XCTAssertNil(t.feed([1: u(5000), 7: u(900)]))                        // 睡醒后第一次不出增量
        XCTAssertEqual(t.feed([1: u(5001), 7: u(900)])?[1]?.cpuTime, 1)
    }
}

final class FloorsTests: XCTestCase {
    typealias S = Floors.Sample
    func s(_ sec: Double, _ v: Double, p: Double = 0.1, e: Double = 0.3, g: Double = 0.05, on: Bool = true) -> S {
        S(seconds: sec, values: [.cpuP: v, .rest: v], pCores: p, eCores: e, gpuUse: g, screenOn: on)
    }

    func testBusyExcludedAndFallback() {
        // 全是忙的样本：用默认值
        let busy = (0..<100).map { _ in s(60, 3.0, p: 2) }
        let r = Floors.compute(keys: [.cpuP], log: busy, recent: [], defaults: ["cpu_p": 0.03])
        XCTAssertEqual(r.value[.cpuP], 0.03); XCTAssertEqual(r.source[.cpuP], .default); XCTAssertEqual(r.overall, .default)
        XCTAssertEqual(Floors.compute(keys: [.cpuP], log: busy, recent: [], defaults: nil).overall, .zero)
        // 日志不够 10 分钟、最近够 2 分钟：recent
        let r2 = Floors.compute(keys: [.cpuP], log: (0..<5).map { _ in s(60, 0.01) }, recent: (0..<30).map { _ in s(5, 0.02) }, defaults: nil)
        XCTAssertEqual(r2.source[.cpuP], .recent); XCTAssertEqual(r2.value[.cpuP], 0.02)
    }

    func testWeightedByDuration() {
        // 一行 60 秒的 0.10 和三行 5 秒的 0.01：按行数第 25 百分位是 0.01，按秒数（15 / 75 = 20%）是 0.10
        let xs: [(value: Double, weight: Double)] = [(0.10, 60)] + Array(repeating: (0.01, 5), count: 3)
        XCTAssertEqual(Floors.weightedQuantile(xs, 0.25), 0.10)   // 按行数是 0.01
    }

    func testScreenOnNotOffWatts() {
        // 屏幕灭着的分钟不进主轨其余；低亮度但屏幕亮着的能进
        let off = (0..<20).map { _ in s(60, 0.5, on: false) }
        let on = (0..<20).map { _ in s(60, 1.2, on: true) }
        XCTAssertEqual(Floors.compute(keys: [.rest], log: off + on, recent: [], defaults: nil).value[.rest], 1.2)
    }
}

final class ClampTests: XCTestCase {
    func pts(_ n: Int, dt: Double, start: Double = 0, e: Double = 1.5) -> [Thermal.ClampSample] {
        (1...n).map { Thermal.ClampSample(end: start + Double($0) * dt, dt: dt, pCores: 0, eCap: 0.972, eCores: e) }
    }

    func testDurations() {
        XCTAssertNil(Thermal.clamp(pts(3, dt: 5), eFloorGHz: 0.972))            // 15 秒不报
        XCTAssertNotNil(Thermal.clamp(pts(12, dt: 5), eFloorGHz: 0.972))        // 60 秒报
        XCTAssertNotNil(Thermal.clamp(pts(2, dt: 30), eFloorGHz: 0.972))        // 30 秒两行
        // 中间断一个点重新计
        let a = pts(6, dt: 5), b = pts(7, dt: 5, start: 40)
        XCTAssertNil(Thermal.clamp(a + b, eFloorGHz: 0.972))
        // E 核没活干不算
        XCTAssertNil(Thermal.clamp(pts(12, dt: 5, e: 0.5), eFloorGHz: 0.972))
    }

    func testECoresWeightedByDuration() {
        // 一个 50 秒的点 E=0.9、两个 5 秒的点 E=2.0：按时长 (45+20)/60≈1.08 ≥ 1；按行数 (0.9+4)/3≈1.63
        // 换成 50 秒 E=0.8、两个 5 秒 E=2.0：按时长 (40+20)/60=1.0 报；再降到 0.7：按时长 0.92 不报，按行数 1.57 会报
        let rows = [Thermal.ClampSample(end: 50, dt: 50, pCores: 0, eCap: 0.972, eCores: 0.7),
                    Thermal.ClampSample(end: 55, dt: 5, pCores: 0, eCap: 0.972, eCores: 2.0),
                    Thermal.ClampSample(end: 60, dt: 5, pCores: 0, eCap: 0.972, eCores: 2.0)]
        XCTAssertNil(Thermal.clamp(rows, eFloorGHz: 0.972))
    }
}

final class StoreMigrationTests: XCTestCase {
    func tmp() -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("silens-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// 0.2 的库：user_version 0、旧结构的 app_hours；迁移后逐 App 的历史清空、整机和各模块保留、版本为 1、raw 分片删掉
    func testMigrateFrom02() throws {
        let dir = tmp()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("raw"), withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dir.appendingPathComponent("silens.db").path, &db), SQLITE_OK)
        sqlite3_exec(db, """
        CREATE TABLE hour_blocks (hour INTEGER, src INTEGER, block TEXT, wh REAL, PRIMARY KEY (hour, src, block));
        CREATE TABLE hours (hour INTEGER, src INTEGER, up_s REAL, screen_s REAL, bright_s REAL, save50_wh REAL,
            other_ex_s REAL, other_ex_wh REAL, idle_screen_s REAL, idle_screen_wh REAL, glass_s REAL, glass_wh REAL, external_s REAL, PRIMARY KEY (hour, src));
        CREATE TABLE app_hours (hour INTEGER, src INTEGER, app TEXT, state INTEGER, mode INTEGER,
            cpu_wh REAL, gpu_wh REAL, active_s REAL, wake_n REAL, wake_s REAL, PRIMARY KEY (hour, src, app, state, mode));
        CREATE TABLE app_exe_hours (hour INTEGER, app TEXT, exe TEXT, mode INTEGER, wh REAL, PRIMARY KEY (hour, app, exe, mode));
        CREATE TABLE apps (app TEXT PRIMARY KEY, name TEXT, via_resp INTEGER);
        CREATE TABLE meta (k TEXT PRIMARY KEY, v TEXT);
        INSERT INTO hour_blocks VALUES (1, 0, 'cpu_p', 2.0), (1, 0, 'sys', 0.5), (1, 0, 'idle', 0.3);
        INSERT INTO hours VALUES (1, 0, 3600, 3000, 1500, 0, 0, 0, 0, 0, 900, 0.4, 0);
        INSERT INTO app_hours VALUES (1, 0, 'com.x', 2, 0, 1, 0.1, 60, 10, 60);
        INSERT INTO apps VALUES ('com.x', 'X', 0);
        INSERT INTO meta VALUES ('baselines', '{}'), ('screen_curve', '{}');
        """, nil, nil, nil)
        sqlite3_close(db)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("raw/raw-1.jsonl").path, contents: Data("{}\n".utf8))

        let s = try Store(dir: dir)
        XCTAssertTrue(s.writable)
        XCTAssertEqual(s.query("PRAGMA user_version").first?.first as? Int64, 1)
        XCTAssertTrue(s.query("SELECT * FROM app_hours").isEmpty)
        XCTAssertEqual(s.query("SELECT block FROM hour_blocks ORDER BY block").compactMap { $0.first as? String }, ["cpu_p"])
        XCTAssertEqual(s.query("SELECT glass_s, up_s FROM hours").first?.compactMap { $0 as? Double }, [0, 3600])
        XCTAssertNil(s.meta("baselines", as: [String: Int].self))
        XCTAssertNotNil(s.meta("screen_curve", as: [String: Int].self))
        XCTAssertNotNil(s.migratedAt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("raw/raw-1.jsonl").path))
        // 新结构能写：ane_wh、is_sys、分钟表
        var d = Store.Delta()
        var av = Store.Delta.AppVals(); av.cpu = 1; av.ane = 0.2
        d.apps[.init(hour: 2, src: 0, app: "sys:x", state: 3, mode: 2)] = av
        d.names["sys:x"] = ("x", false, true)
        var m = Store.Minute(); m.add("total", 5, 30); m.awake = 30
        d.minutes[100] = m
        XCTAssertTrue(s.commit(d))
        XCTAssertTrue(s.commit(d))       // 再提交一次：在已有的数上加
        XCTAssertEqual(s.query("SELECT ane_wh FROM app_hours").first?.first as? Double, 0.4)
        XCTAssertEqual(s.query("SELECT is_sys FROM apps").first?.first as? Int64, 1)
        let mm = s.minutes(from: 0, to: 1000)[100]!
        XCTAssertEqual(mm.awake, 60); XCTAssertEqual(mm.mean("total"), 5); XCTAssertEqual(mm.vals["total"]![1], 60)
        // 再打开一次不会再迁移
        let s2 = try Store(dir: dir)
        XCTAssertEqual(s2.query("SELECT count(*) FROM app_hours").first?.first as? Int64, 1)
    }

    /// 24 小时、7 天的查询要包含还没写盘的增量，提交后不重复计；清除历史连内存一起清（方案 §7.4、§12.2）
    func testPendingDeltaAndClear() throws {
        let s = try Store(dir: tmp())
        let smp = Sampler(profile: nil, store: s)
        let hour = Int(Clock.wall / 3600)
        var d = Store.Delta()
        var av = Store.Delta.AppVals(); av.cpu = 0.5
        for i in 0..<70 { d.apps[.init(hour: hour, src: 0, app: "a\(i)", state: 0, mode: 3)] = av }
        smp.delta = d
        XCTAssertTrue(s.ranking(hours: 24, now: Clock.wall, mode: 3).isEmpty)          // 库是空的，数只在内存里
        smp.commitPending()
        XCTAssertEqual(s.ranking(hours: 24, now: Clock.wall, mode: 3, limit: nil).count, 70)
        XCTAssertEqual(s.ranking(hours: 24, now: Clock.wall, mode: 3).count, 60)
        smp.delta = d; smp.commitPending()                                            // 10 秒内不再提交
        smp.delta = Store.Delta(); smp.commitPending()
        XCTAssertEqual(s.ranking(hours: 24, now: Clock.wall, mode: 3, limit: nil).first?.wh, 0.5)   // 没有重复计
        // 清除：库、内存增量、还没写盘的原始行都清掉，之后写盘不会写回来
        smp.delta = d
        s.appendRaw(PowerRow(ts: Clock.wall, dt: 30, b: Breakdown(total: 1, main: 1, off: 0, usb: 0, ac: false, blocks: [], railsOther: 0, rest: 0), src: 0, bright: nil))
        smp.clearHistory()
        XCTAssertTrue(smp.delta.isEmpty)
        s.flushRaw()
        XCTAssertTrue(s.loadRaw(since: 0).isEmpty)
        XCTAssertTrue(s.ranking(hours: 24, now: Clock.wall, mode: 3).isEmpty)
    }

    func testFreshDatabase() throws {
        let s = try Store(dir: tmp())
        XCTAssertEqual(s.query("PRAGMA user_version").first?.first as? Int64, 1)
        XCTAssertNil(s.migratedAt)
        XCTAssertFalse(s.query("SELECT name FROM sqlite_master WHERE name = 'minutes'").isEmpty)
    }

    /// 跨分钟的点按重叠秒数拆到两行；等级表的累计
    func testMinuteSplit() {
        var b = Breakdown(total: 10, main: 6, off: 3, usb: 0, ac: false, blocks: [2, 1], railsOther: 0, rest: 3)
        b.off = 3
        var p = PointRow(ts: 6003, dt: 6, src: 0, b: b, usbLoss: 0, acLoss: 0, acIn: nil, bright: 0.5, builtinOn: true, externalOn: false)
        p.th.level = 1; p.th.pCores = 5; p.th.pGHz = 4; p.th.pCap = 4.6
        var ms: [Int: Store.Minute] = [:]
        Store.Minute.add(p, to: &ms, blockIDs: ["cpu_p", "gpu"], nP: 6)
        XCTAssertEqual(ms[99]!.awake, 3, accuracy: 1e-9); XCTAssertEqual(ms[100]!.awake, 3, accuracy: 1e-9)
        XCTAssertEqual(ms[99]!.mean("cpu_p"), 2); XCTAssertEqual(ms[100]!.on, 3, accuracy: 1e-9)
        // 等级 1：秒、P 占满秒、GHz×秒、最高档×秒、有效秒、W×秒
        for (a, b) in zip(ms[100]!.lv["1"]!, [3, 3, 12, 13.8, 3, 30]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        let f = ms[100]!.floorSample(blockIDs: ["cpu_p", "gpu"])!
        XCTAssertEqual(f.values[.cpuP], 2); XCTAssertTrue(f.screenOn)
    }
}
