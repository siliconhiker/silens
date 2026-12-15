import Darwin
import Foundation

/// 一个进程在一个分摊周期里的增量
public struct ProcDelta: Sendable {
    public var pid: Int32 = 0
    public var identity: Identity
    /// 在 P 核、E 核上跑的时间（秒）
    public var pSeconds: Double
    public var eSeconds: Double
    /// 内核按自己的模型给这个进程记的 CPU 能量（焦耳），P 核部分和 E 核部分。只拿来当分摊的权重：
    /// 同样 6 秒 CPU 时间，P 核满频和 E 核低频的能量差 26 倍（M5 实测），按时间分会严重失真；
    /// 但它的绝对值比电源轨实测高约 1.6 倍，所以总量以电源轨为准
    public var pJoules: Double
    public var eJoules: Double
    /// 空闲唤醒次数（ri_pkg_idle_wkups，活动监视器里的“空闲唤醒”）
    public var idleWakeups: Double
    // App 表和判定用（和看板 collector.py 的 _KEYS 一一对应）：
    public var instructions = 0.0, cycles = 0.0, pInstructions = 0.0, pCycles = 0.0
    /// 可运行的时间（含在核上跑的），缺页等待的时间，秒
    public var runnableSeconds = 0.0, pageWaitSeconds = 0.0
    public var pageins = 0.0
    /// 全部唤醒（ri_interrupt_wkups）；idleWakeups 是其中把芯片从空闲叫醒的那部分
    public var interruptWakeups = 0.0
    public var diskRead = 0.0, diskWrite = 0.0
    /// 当前的物理内存占用（不是增量），字节
    public var footprint = 0.0

    public var cpuSeconds: Double { pSeconds + eSeconds }
    /// 这一段里有没有动静（没有的只用来算内存）
    public var active: Bool { cpuSeconds > 0 || pJoules + eJoules > 0 || idleWakeups > 0 }
}

/// 读所有能读的进程的累计 CPU 时间、能量、唤醒，和上一次相减。不需要 root；root 和别的用户的进程读不到，
/// 那部分由分摊时的“系统和读不到的进程”兜住
public final class ProcessSampler {
    private struct Key: Hashable { var pid: Int32; var start: UInt64 }
    private struct Counters {
        var time, ptime, energy, penergy, wakeups: UInt64
        var ins = UInt64(0), cyc = UInt64(0), pins = UInt64(0), pcyc = UInt64(0), runnable = UInt64(0), pagewait = UInt64(0)
        var pageins = UInt64(0), intwk = UInt64(0), diskR = UInt64(0), diskW = UInt64(0)
    }
    private var prev: [Key: Counters] = [:]
    private var prevAbs: UInt64 = 0
    private var primed = false
    public let resolver: IdentityResolver

    /// 上一次 sample 读得到 rusage 的进程（App 表判断“组里有读不到的进程”用）
    public private(set) var readablePids: Set<Int32> = []

    public init(resolver: IdentityResolver) { self.resolver = resolver }

    /// 丢掉基线（睡醒以后），下一次 sample 只建基线
    public func reset() { prev = [:]; primed = false }

    /// 距上次调用的增量。第一次调用（或 reset 之后）只建基线，返回 nil
    public func sample() -> [ProcDelta]? {
        let nowAbs = mach_absolute_time()
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        var cur: [Key: Counters] = [:]
        var out: [ProcDelta] = []
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            var ru = rusage_info_v6()
            let ok = withUnsafeMutablePointer(to: &ru) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard ok == 0 else { continue }
            let k = Key(pid: pid, start: ru.ri_proc_start_abstime)
            let c = Counters(time: ru.ri_user_time &+ ru.ri_system_time, ptime: ru.ri_user_ptime &+ ru.ri_system_ptime,
                             energy: ru.ri_energy_nj, penergy: ru.ri_penergy_nj, wakeups: ru.ri_pkg_idle_wkups,
                             ins: ru.ri_instructions, cyc: ru.ri_cycles, pins: ru.ri_pinstructions, pcyc: ru.ri_pcycles,
                             runnable: ru.ri_runnable_time, pagewait: ru.ri_page_wait_time_mach,
                             pageins: ru.ri_pageins, intwk: ru.ri_interrupt_wkups, diskR: ru.ri_diskio_bytesread, diskW: ru.ri_diskio_byteswritten)
            cur[k] = c
            guard primed else { continue }
            let base: Counters
            if let p = prev[k] { base = p }
            // 上次采样之后才启动的进程：累计值全部发生在这一段里，从 0 算。
            // 早就存在、只是刚变得可读的进程：累计值不属于这一段，这一轮只建基线
            else if ru.ri_proc_start_abstime > prevAbs { base = Counters(time: 0, ptime: 0, energy: 0, penergy: 0, wakeups: 0) }
            else { continue }
            func d(_ a: UInt64, _ b: UInt64) -> UInt64 { a >= b ? a - b : 0 }
            let t = Clock.seconds(ticks: d(c.time, base.time)), pt = Clock.seconds(ticks: d(c.ptime, base.ptime))
            let ej = Double(d(c.energy, base.energy)) / 1e9, pj = Double(d(c.penergy, base.penergy)) / 1e9
            let wk = Double(d(c.wakeups, base.wakeups))
            var pd = ProcDelta(pid: pid, identity: resolver.resolve(pid: pid, start: ru.ri_proc_start_abstime),
                               pSeconds: min(pt, t), eSeconds: max(0, t - pt), pJoules: pj, eJoules: max(0, ej - pj), idleWakeups: wk)
            pd.instructions = Double(d(c.ins, base.ins)); pd.cycles = Double(d(c.cyc, base.cyc))
            pd.pInstructions = Double(d(c.pins, base.pins)); pd.pCycles = Double(d(c.pcyc, base.pcyc))
            // runnable_time、page_wait_time_mach 和 CPU 时间一样是 mach 时间单位（看板 collector.py 同样乘 TICK_NS）
            pd.runnableSeconds = Clock.seconds(ticks: d(c.runnable, base.runnable)); pd.pageWaitSeconds = Clock.seconds(ticks: d(c.pagewait, base.pagewait))
            pd.pageins = Double(d(c.pageins, base.pageins)); pd.interruptWakeups = Double(d(c.intwk, base.intwk))
            pd.diskRead = Double(d(c.diskR, base.diskR)); pd.diskWrite = Double(d(c.diskW, base.diskW))
            pd.footprint = Double(ru.ri_phys_footprint)
            out.append(pd)
        }
        readablePids = Set(cur.keys.map(\.pid))
        resolver.prune(alive: readablePids)
        defer { prev = cur; prevAbs = nowAbs; primed = true }
        return primed ? out : nil
    }
}
