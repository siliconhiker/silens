@testable import SiLensCore
import XCTest

final class AppTableTests: XCTestCase {
    private func proc(_ pid: Int32, exe: String, p: Double, e: Double, ins: Double = 0, cyc: Double = 0, pins: Double = 0, pcyc: Double = 0,
                      run: Double = 0, wk: Double = 0, idle: Double = 0, mem: Double = 0) -> ProcDelta {
        var d = ProcDelta(pid: pid, identity: Identity(key: AppKey("app"), name: "App", exe: exe, viaResponsibility: false),
                          pSeconds: p, eSeconds: e, pJoules: 0, eJoules: 0, idleWakeups: idle)
        d.instructions = ins; d.cycles = cyc; d.pInstructions = pins; d.pCycles = pcyc
        d.runnableSeconds = run; d.interruptWakeups = wk; d.footprint = mem
        return d
    }

    /// 和看板 collector.py 同口径：先加再除；P 核唤醒按各进程的 P 核时间比例估；子进程按可执行文件名合并
    func testAggregate() throws {
        let ps = [
            proc(1, exe: "main", p: 3, e: 1, ins: 8e9, cyc: 4e9, pins: 7e9, pcyc: 3e9, run: 5, wk: 100, mem: 1e9),
            proc(2, exe: "helper", p: 0, e: 2, ins: 1e9, cyc: 2e9, run: 2, wk: 50, mem: 2e8),
            proc(3, exe: "helper", p: 0, e: 0, mem: 1e8),
        ]
        let a = try XCTUnwrap(AppTable.aggregate(ps, dt: 10))
        XCTAssertEqual(a.count, 3)
        XCTAssertEqual(a.cpuPct, 60, accuracy: 1e-9)
        XCTAssertEqual(a.pCpuPct, 30, accuracy: 1e-9)
        XCTAssertEqual(a.peakProcPct, 40, accuracy: 1e-9)
        XCTAssertEqual(a.ipc!, 1.5, accuracy: 1e-9)           // 9e9 / 6e9
        XCTAssertEqual(a.ipcP!, 7.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(a.ipcE!, 2.0 / 3, accuracy: 1e-9)      // (9e9-7e9) / (6e9-3e9)
        XCTAssertEqual(a.ghz!, 1.0, accuracy: 1e-9)           // 6e9 周期 / 6 秒
        XCTAssertEqual(a.schedWait, 1.0 / 7, accuracy: 1e-9)  // (7-6)/7
        XCTAssertEqual(a.pWakeupsPerSec, 7.5, accuracy: 1e-9) // 100×3/4 ÷ 10
        XCTAssertEqual(a.wakeProc, "main")
        XCTAssertEqual(a.memBytes, 1.3e9, accuracy: 1)
        XCTAssertEqual(a.subs.map(\.name), ["main", "helper"])
        XCTAssertEqual(a.subs[1].count, 2)
        XCTAssertNil(a.subs[1].ipcP)                          // 没上过 P 核
    }

    /// 只有一种可执行文件时不给子进程行；周期太少时 IPC 不可信
    func testSingleExeAndLowCycles() throws {
        let a = try XCTUnwrap(AppTable.aggregate([proc(1, exe: "x", p: 0, e: 0.001, ins: 1e5, cyc: 5e5)], dt: 30))
        XCTAssertTrue(a.subs.isEmpty)
        XCTAssertNil(a.ipc)
        XCTAssertNil(AppTable.aggregate([], dt: 30))
    }

    /// 组里有读不到的进程时 CPU、内存取两份里大的，判定仍按 rusage 那份；系统账户的组用应用组账
    func testRowMixedAndSystem() throws {
        let p = try XCTUnwrap(AppTable.aggregate([proc(1, exe: "x", p: 0.3, e: 0, ins: 3e9, cyc: 1e9, pins: 3e9, pcyc: 1e9, run: 0.3, mem: 1e8)], dt: 30))
        let mixed = AppTable.row(procs: p, hasUnreadable: true, coalCPUPct: 50, coalMem: 5e8, coal: (0, 0, 0, 0), coalWakeupsPerSec: 0,
                                 memPressure: 1, clampEGHz: nil)
        XCTAssertEqual(mixed.cpuPct, 50)
        XCTAssertEqual(mixed.memBytes, 5e8)
        XCTAssertNotNil(mixed.schedWait)
        let sys = AppTable.row(procs: nil, hasUnreadable: true, coalCPUPct: 20, coalMem: 1e8, coal: (4e9, 2e9, 3e9, 1e9), coalWakeupsPerSec: 9,
                               memPressure: 1, clampEGHz: nil)
        XCTAssertEqual(sys.cpuPct, 20)
        XCTAssertNil(sys.pShare)
        XCTAssertNil(sys.schedWait)
        XCTAssertEqual(sys.ipc!, 2, accuracy: 1e-9)
        XCTAssertEqual(sys.ipcE!, 1, accuracy: 1e-9)
    }
}
