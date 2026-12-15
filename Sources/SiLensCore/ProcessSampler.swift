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
}

/// 读所有能读的进程的累计 CPU 时间、能量、唤醒，和上一次相减。不需要 root；root 和别的用户的进程读不到，
/// 那部分由分摊时的“系统和读不到的进程”兜住
public final class ProcessSampler {
    private struct Key: Hashable { var pid: Int32; var start: UInt64 }
    private struct Counters { var time, ptime, energy, penergy, wakeups: UInt64 }
    private var prev: [Key: Counters] = [:]
    private var prevAbs: UInt64 = 0
    private var primed = false
    public let resolver: IdentityResolver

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
                             energy: ru.ri_energy_nj, penergy: ru.ri_penergy_nj, wakeups: ru.ri_pkg_idle_wkups)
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
            guard t > 0 || ej > 0 || wk > 0 else { continue }
            out.append(ProcDelta(pid: pid, identity: resolver.resolve(pid: pid, start: ru.ri_proc_start_abstime),
                                 pSeconds: min(pt, t), eSeconds: max(0, t - pt), pJoules: pj, eJoules: max(0, ej - pj), idleWakeups: wk))
        }
        resolver.prune(alive: Set(cur.keys.map(\.pid)))
        defer { prev = cur; prevAbs = nowAbs; primed = true }
        return primed ? out : nil
    }
}
