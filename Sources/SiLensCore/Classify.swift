import Foundation

/// 每个 App 卡在哪里的判定（和 mac-perf-dashboard 的 classify.py 同一组规则和门槛）。
/// 没有 root 时只能看“代理信号”：IPC、P / E 核时间占比、排队时间、缺页等待。IPC 低分不清是缓存缺失、
/// 分支误预测还是前端取指，所以标签写明“待 PMU 确认”。纯函数。
public enum Classify {
    public static let idleCPUPct = 2.0
    public static let schedWaitFrac = 0.30
    public static let pagewaitPct = 5.0
    public static let busyProcPct = 40.0
    public static let busyAppPct = 80.0
    public static let ipcHigh = (p: 3.0, e: 1.8)
    public static let ipcLow = (p: 1.3, e: 0.9)

    public enum Tone: String, Codable, Sendable { case sched, stall, idle, mem, light, cpu, mixed }

    public struct Verdict: Sendable, Equatable {
        /// 中文标签是存进历史的值（和看板日志里的一样）
        public var label: LocalizedText
        public var tone: Tone
        public var why: LocalizedText
    }

    /// 一个 App（当前用户的应用组）这一周期的指标
    public struct App: Sendable {
        public var cpuPct: Double
        /// 最忙的那个进程占一个核的百分之几
        public var peakProcPct: Double
        /// P 核时间占比
        public var pShare: Double?
        public var ipc: Double?, ipcP: Double?, ipcE: Double?
        public var ghz: Double?
        /// 线程卡在缺页上的时间占墙钟的百分比；每秒换入页数
        public var pagewaitPct: Double, pageinsPerSec: Double
        /// 可运行时间里等调度的比例
        public var schedWait: Double
        public init(cpuPct: Double, peakProcPct: Double, pShare: Double?, ipc: Double?, ipcP: Double?, ipcE: Double?, ghz: Double?,
                    pagewaitPct: Double, pageinsPerSec: Double, schedWait: Double) {
            self.cpuPct = cpuPct; self.peakProcPct = peakProcPct; self.pShare = pShare; self.ipc = ipc; self.ipcP = ipcP
            self.ipcE = ipcE; self.ghz = ghz; self.pagewaitPct = pagewaitPct; self.pageinsPerSec = pageinsPerSec; self.schedWait = schedWait
        }
    }

    /// 系统账户的应用组：只有整组的 CPU、指令数、周期数（分 P 核）
    public struct Group: Sendable {
        public var cpuPct: Double
        /// P 核周期 ÷ 总周期（近似 P 核时间占比）
        public var pCycleShare: Double?
        public var ipc: Double?, ipcP: Double?, ipcE: Double?
        public init(cpuPct: Double, pCycleShare: Double?, ipc: Double?, ipcP: Double?, ipcE: Double?) {
            self.cpuPct = cpuPct; self.pCycleShare = pCycleShare; self.ipc = ipc; self.ipcP = ipcP; self.ipcE = ipcE
        }
    }

    static let idleL = L("空闲", "Idle"), eStuck = L("压在 E 核", "Stuck on E cores"), memBound = L("疑似访存受限", "Likely memory-bound")
    static let paging = L("换页等待", "Paging"), waitCore = L("排队等核", "Waiting for a core"), light = L("轻载", "Light load")
    static let compute = L("计算密集", "Compute-bound"), lowIPC = L("低 IPC", "Low IPC"), mixed = L("混合", "Mixed"), active = L("活跃", "Active")

    private static func f(_ x: Double, _ d: Int) -> String { String(format: "%.\(d)f", x) }

    /// 先看两条“按 P/E 核比较”的规则，再走默认规则。clampEGHz：系统停用了 P 簇时 E 簇被压在的频率
    public static func app(_ a: App, memPressure: Int = 1, clampEGHz: Double? = nil) -> Verdict {
        let busy = a.peakProcPct >= busyProcPct
        let ps = a.pShare ?? 0
        if a.peakProcPct >= 70 && ps < 0.15 {
            let ghz = a.ghz.map { L("，等效 \(f($0, 2)) GHz", ", effectively \(f($0, 2)) GHz") } ?? L("", "")
            let tail = clampEGHz != nil
                ? L("系统停用了整个 P 簇，所有 App 都一样，和它自己的 QoS 无关", "the system has switched off the whole P cluster, same for every app, unrelated to its own QoS")
                : L("是 QoS 把它放在 E 核，换到 P 核大约快 2–3 倍", "QoS put it on E cores; on P cores it would run about 2–3× faster")
            return Verdict(label: eStuck, tone: .sched,
                           why: L("最忙的进程占一个核的 \(f(a.peakProcPct, 0))%，但只有 \(f(100 * ps, 0))% 时间在 P 核", "The busiest process uses \(f(a.peakProcPct, 0))% of a core, but only \(f(100 * ps, 0))% of its time is on P cores")
                                + ghz + L("；", "; ") + tail)
        }
        if busy, let ip = a.ipcP, let ie = a.ipcE, ip > 0, ie > 0, ps >= 0.2, ps <= 0.8 {
            let ratio = ip / ie
            if ratio < 1.2 && ip < 1.0 {
                return Verdict(label: memBound, tone: .stall,
                               why: L("P 核 IPC \(f(ip, 2)) 只有 E 核 \(f(ie, 2)) 的 \(f(ratio, 2)) 倍且不到 1，更宽的核没换来更高的 IPC，和实测的追指针负载特征一致；待 PMU 确认",
                                      "P core IPC \(f(ip, 2)) is only \(f(ratio, 2))× the E core's \(f(ie, 2)) and below 1; the wider core didn't buy a higher IPC, which matches measured pointer-chasing loads; needs PMU counters to confirm"))
            }
        }
        if a.cpuPct < idleCPUPct { return Verdict(label: idleL, tone: .idle, why: L("CPU 占用不到一个核的 2%", "Uses under 2% of one core")) }
        if a.pagewaitPct > pagewaitPct || (memPressure >= 2 && a.pageinsPerSec > 50) {
            return Verdict(label: paging, tone: .mem, why: L("线程有 \(f(a.pagewaitPct, 0))% 的墙钟时间卡在缺页上，属于内存容量瓶颈",
                                                              "Threads spend \(f(a.pagewaitPct, 0))% of wall-clock time stuck on page faults: not enough memory"))
        }
        if a.schedWait > schedWaitFrac && a.cpuPct > 20 {
            let cause = clampEGHz.map { L("系统停用了 P 簇，所有线程挤在 \(f($0, 2)) GHz 的 E 核上，是整机被限速，不是这个 App 的问题",
                                          "the system has switched off the P cluster and every thread is squeezed onto E cores at \(f($0, 2)) GHz; the whole Mac is throttled, not just this app") }
                ?? L("核不够用或被 QoS 压着", "not enough cores, or QoS is holding it back")
            return Verdict(label: waitCore, tone: .sched, why: L("可运行时间里有 \(f(100 * a.schedWait, 0))% 在等调度，", "\(f(100 * a.schedWait, 0))% of the time it's ready to run is spent waiting for a core; ") + cause)
        }
        let kind = ps >= 0.5 ? "P" : "E"
        guard let ipc = (kind == "P" ? a.ipcP : a.ipcE) ?? a.ipc else {
            return Verdict(label: active, tone: .mixed, why: L("周期数太少，IPC 不可信", "Too few cycles to trust the IPC"))
        }
        let whereT = L("\(f(100 * ps, 0))% 时间在 P 核", "\(f(100 * ps, 0))% of time on P cores")
        if a.peakProcPct < busyProcPct && a.cpuPct < busyAppPct {
            return Verdict(label: light, tone: .light, why: L("没有进程接近跑满一个核，谈不上瓶颈；\(kind) 核 IPC \(f(ipc, 2))，", "No process is close to maxing out a core, so there's no bottleneck to speak of; \(kind) core IPC \(f(ipc, 2)), ") + whereT)
        }
        return ipcVerdict(kind: kind, ipc: ipc, whereT: L("；", "; ") + whereT, suffix: L("", ""))
    }

    private static func ipcVerdict(kind: String, ipc: Double, whereT: LocalizedText, suffix: LocalizedText) -> Verdict {
        let hi = kind == "P" ? ipcHigh.p : ipcHigh.e, lo = kind == "P" ? ipcLow.p : ipcLow.e
        if ipc >= hi {
            return Verdict(label: compute, tone: .cpu, why: L("\(kind) 核 IPC \(f(ipc, 2))，流水线在高效退休指令", "\(kind) core IPC \(f(ipc, 2)); the pipeline is retiring instructions efficiently") + whereT + suffix)
        }
        if ipc <= lo {
            return Verdict(label: lowIPC, tone: .stall, why: L("\(kind) 核 IPC \(f(ipc, 2))，疑似访存或前端停顿，待 PMU 确认", "\(kind) core IPC \(f(ipc, 2)); likely stalled on memory or the front end, needs PMU counters to confirm") + whereT + suffix)
        }
        return Verdict(label: mixed, tone: .mixed, why: L("\(kind) 核 IPC \(f(ipc, 2))，介于两者之间", "\(kind) core IPC \(f(ipc, 2)), between the two") + whereT + suffix)
    }

    /// 系统账户的组：能判空闲、压在 E 核（按整组）、轻载（按整组 CPU）、计算密集、低 IPC、混合；跳过三条要逐进程数据的
    public static func group(_ g: Group, clampEGHz: Double? = nil) -> Verdict {
        let note = L("；系统进程只按应用组数据判，没算换页等待、排队等核、疑似访存受限",
                     ". System processes are judged on app group data only, without Paging, Waiting for a core or Likely memory-bound")
        let cpu = g.cpuPct
        if cpu < idleCPUPct {
            return Verdict(label: idleL, tone: .idle, why: L("整组 CPU 占用不到一个核的 \(f(idleCPUPct, 0))%", "The group uses under \(f(idleCPUPct, 0))% of one core") + note)
        }
        if let ps = g.pCycleShare, cpu >= 70, ps < 0.15 {
            let why = clampEGHz != nil ? L("系统停用了整个 P 簇，所有进程都一样", "the system has switched off the whole P cluster, same for every process")
                                       : L("被 QoS 放在 E 核", "QoS put it on E cores")
            return Verdict(label: eStuck, tone: .sched, why: L("整组占 \(f(cpu, 0))% 个核，P 核周期只占 \(f(100 * ps, 0))%，", "The group uses \(f(cpu, 0))% of a core with only \(f(100 * ps, 0))% of cycles on P cores; ") + why + note)
        }
        let kind = (g.pCycleShare ?? 0) >= 0.5 ? "P" : "E"
        guard let ipc = (kind == "P" ? g.ipcP : g.ipcE) ?? g.ipc else {
            return Verdict(label: active, tone: .mixed, why: L("周期数太少，IPC 不可信", "Too few cycles to trust the IPC") + note)
        }
        let whereZ = g.pCycleShare.map { "P 核周期占 \(f(100 * $0, 0))%" } ?? ""
        let whereE = g.pCycleShare.map { "; \(f(100 * $0, 0))% of cycles on P cores" } ?? ""
        if cpu < busyProcPct {
            return Verdict(label: light, tone: .light,
                           why: L("整组 CPU 占用 \(f(cpu, 1))%，不到一个核的 \(f(busyProcPct, 0))%（按整组算，不是最忙的单个进程），谈不上瓶颈；\(kind) 核 IPC \(f(ipc, 2))，\(whereZ)",
                                  "The group uses \(f(cpu, 1))% CPU, under \(f(busyProcPct, 0))% of a core (counted for the whole group, not the busiest process), so there's no bottleneck to speak of; \(kind) core IPC \(f(ipc, 2))\(whereE)") + note)
        }
        // 和看板一字不差：中文总是“；”接 P 核周期占比（读不到时为空），英文占比自带“; ”
        return ipcVerdict(kind: kind, ipc: ipc, whereT: LocalizedText("；" + whereZ, whereE), suffix: note)
    }
}
