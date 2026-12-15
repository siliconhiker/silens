import Foundation

/// App 表里按进程算的那些量（和看板 collector.py 的 _diff 同一个算法）：一个应用组里读得到 rusage 的进程先加起来再除，
/// 再按可执行文件名合并成子进程行。系统账户的组读不到 rusage，没有这一份，表上用应用组账。纯函数
public enum AppTable {
    /// 周期数少于这个时 IPC 不可信（看板 1e6）
    static let minCycles = 1e6

    /// 子进程行：同名可执行文件合并
    public struct Sub: Sendable, Identifiable, Equatable {
        public var id: String { name }
        public var name: String
        public var count: Int
        public var cpuPct: Double, pCpuPct: Double
        public var pShare: Double?
        public var ipc: Double?, ipcP: Double?, ipcE: Double?
        public var memBytes: Double
        public var diskBps: Double
        public var schedWait: Double
        public var wakeupsPerSec: Double, idleWakeupsPerSec: Double
        /// 内核模型给它记的 CPU 功率，W（只作对照，功耗按应用组归在主行）
        public var modelW: Double
    }

    public struct Procs: Sendable, Equatable {
        public var count: Int
        public var cpuPct: Double, pCpuPct: Double
        /// 组里最忙的那个进程占一个核的百分之几
        public var peakProcPct: Double
        public var pShare: Double?
        public var ipc: Double?, ipcP: Double?, ipcE: Double?
        /// 等效频率 = 周期数 ÷ CPU 秒
        public var ghz: Double?
        public var memBytes: Double
        /// 可运行时间里没排上核的比例
        public var schedWait: Double
        public var pagewaitPct: Double, pageinsPerSec: Double
        public var wakeupsPerSec: Double
        /// 估算落在 P 核上的唤醒：各进程的唤醒数 × 它的 P 核时间占比
        public var pWakeupsPerSec: Double
        /// 组里（估算）在 P 核上唤醒最多的进程
        public var wakeProc: String?
        public var instructions: Double, cycles: Double, pInstructions: Double, pCycles: Double
        /// 子进程行（可执行文件不止一种时才有），按 CPU、内存排，最多 20 行
        public var subs: [Sub]
    }

    private struct Acc {
        var n = 0, cpu = 0.0, pcpu = 0.0, ins = 0.0, cyc = 0.0, pins = 0.0, pcyc = 0.0, run = 0.0, pgw = 0.0, pgin = 0.0
        var wk = 0.0, idleWk = 0.0, disk = 0.0, mem = 0.0, joules = 0.0
        mutating func add(_ p: ProcDelta) {
            n += 1; cpu += p.cpuSeconds; pcpu += p.pSeconds; ins += p.instructions; cyc += p.cycles; pins += p.pInstructions; pcyc += p.pCycles
            run += p.runnableSeconds; pgw += p.pageWaitSeconds; pgin += p.pageins; wk += p.interruptWakeups; idleWk += p.idleWakeups
            disk += p.diskRead + p.diskWrite; mem += p.footprint; joules += p.pJoules + p.eJoules
        }
        func ipcs() -> (Double?, Double?, Double?) {
            (cyc > minCycles ? ins / cyc : nil, pcyc > minCycles ? pins / pcyc : nil, cyc - pcyc > minCycles ? (ins - pins) / (cyc - pcyc) : nil)
        }
        var wait: Double { run > 1e-3 ? max(0, run - cpu) / run : 0 }
    }

    public static func aggregate(_ ps: [ProcDelta], dt: Double) -> Procs? {
        guard !ps.isEmpty, dt > 0 else { return nil }
        var a = Acc(), peak = 0.0, pWake = 0.0, wakePeak = 0.0, wakeProc: String?
        var subs: [String: Acc] = [:]
        for p in ps {
            a.add(p)
            peak = max(peak, p.cpuSeconds)
            // 内核不按核的类型分开记唤醒：按这个进程花在 P 核上的 CPU 时间比例估
            let pw = p.cpuSeconds > 0 ? p.interruptWakeups * p.pSeconds / p.cpuSeconds : 0
            pWake += pw
            if pw > wakePeak { wakePeak = pw; wakeProc = p.identity.exe }
            subs[p.identity.exe, default: Acc()].add(p)
        }
        let (ipc, ipcP, ipcE) = a.ipcs()
        var rows: [Sub] = []
        if subs.count > 1 {
            rows = subs.map { name, s in
                let (i, ip, ie) = s.ipcs()
                return Sub(name: name, count: s.n, cpuPct: 100 * s.cpu / dt, pCpuPct: 100 * s.pcpu / dt, pShare: s.cpu > 0 ? s.pcpu / s.cpu : nil,
                           ipc: i, ipcP: ip, ipcE: ie, memBytes: s.mem, diskBps: s.disk / dt, schedWait: s.wait,
                           wakeupsPerSec: s.wk / dt, idleWakeupsPerSec: s.idleWk / dt, modelW: s.joules / dt)
            }
            .sorted { ($0.cpuPct, $0.memBytes) > ($1.cpuPct, $1.memBytes) }
            rows = Array(rows.prefix(20))
        }
        return Procs(count: a.n, cpuPct: 100 * a.cpu / dt, pCpuPct: 100 * a.pcpu / dt, peakProcPct: 100 * peak / dt,
                     pShare: a.cpu > 0 ? a.pcpu / a.cpu : nil, ipc: ipc, ipcP: ipcP, ipcE: ipcE,
                     ghz: a.cpu > 1e-3 ? a.cyc / a.cpu / 1e9 : nil, memBytes: a.mem, schedWait: a.wait,
                     pagewaitPct: 100 * a.pgw / dt, pageinsPerSec: a.pgin / dt, wakeupsPerSec: a.wk / dt,
                     pWakeupsPerSec: pWake / dt, wakeProc: wakeProc,
                     instructions: a.ins, cycles: a.cyc, pInstructions: a.pins, pCycles: a.pcyc, subs: rows)
    }

    /// 一行在表上显示的量：当前用户的组用 rusage 那份，组里有读不到的进程时 CPU 和内存取两份里大的（看板 apppower.py 的混合组规则）；
    /// 系统账户的组只有应用组账
    public struct Row: Sendable, Equatable {
        public var cpuPct: Double
        /// P 核时间占比；系统账户的组为 nil（条不分段）
        public var pShare: Double?
        public var pCpuPct: Double
        public var ipc: Double?, ipcP: Double?, ipcE: Double?
        public var memBytes: Double
        /// 排队；系统账户的组为 nil
        public var schedWait: Double?
        public var wakeupsPerSec: Double
        public var verdict: Classify.Verdict
    }

    public static func row(procs: Procs?, hasUnreadable: Bool, coalCPUPct: Double, coalMem: Double,
                           coal: (ins: Double, cyc: Double, pins: Double, pcyc: Double), coalWakeupsPerSec: Double,
                           memPressure: Int, clampEGHz: Double?) -> Row {
        if let p = procs {
            let cpu = hasUnreadable ? max(p.cpuPct, coalCPUPct) : p.cpuPct
            let mem = hasUnreadable ? max(p.memBytes, coalMem) : p.memBytes
            // 判定用 rusage 那份 CPU（看板 server.py 先判定、apppower.split 才取大的）
            let v = Classify.app(.init(cpuPct: p.cpuPct, peakProcPct: p.peakProcPct, pShare: p.pShare, ipc: p.ipc, ipcP: p.ipcP, ipcE: p.ipcE, ghz: p.ghz,
                                       pagewaitPct: p.pagewaitPct, pageinsPerSec: p.pageinsPerSec, schedWait: p.schedWait),
                                 memPressure: memPressure, clampEGHz: clampEGHz)
            return Row(cpuPct: cpu, pShare: p.pShare, pCpuPct: p.pCpuPct, ipc: p.ipc, ipcP: p.ipcP, ipcE: p.ipcE, memBytes: mem,
                       schedWait: p.schedWait, wakeupsPerSec: p.wakeupsPerSec, verdict: v)
        }
        let c = coal
        let ipc = c.cyc > minCycles ? c.ins / c.cyc : nil, ipcP = c.pcyc > minCycles ? c.pins / c.pcyc : nil
        let ipcE = c.cyc - c.pcyc > minCycles ? (c.ins - c.pins) / (c.cyc - c.pcyc) : nil
        let v = Classify.group(.init(cpuPct: coalCPUPct, pCycleShare: c.cyc > minCycles ? c.pcyc / c.cyc : nil, ipc: ipc, ipcP: ipcP, ipcE: ipcE),
                               clampEGHz: clampEGHz)
        return Row(cpuPct: coalCPUPct, pShare: nil, pCpuPct: 0, ipc: ipc, ipcP: ipcP, ipcE: ipcE, memBytes: coalMem,
                   schedWait: nil, wakeupsPerSec: coalWakeupsPerSec, verdict: v)
    }
}
