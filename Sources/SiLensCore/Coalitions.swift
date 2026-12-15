import CSys
import Darwin
import Foundation

/// 内核给每个资源应用组（coalition）记的累计账。一个 App 和它启动的辅助进程同属一个应用组；
/// 组里已经退出的进程也算在账上。不需要 root，系统账户的进程也读得到。
/// 能耗是内核按芯片能耗模型记的（不是实测），只用来定比例。
public struct CoalitionUsage: Sendable, Equatable {
    public var cpuTime: Double          // 秒
    public var cpuPTime: Double         // 其中在 P 核上的，秒
    public var energyJ: Double          // CPU 模型能耗
    public var gpuTime: Double          // 秒
    public var gpuEnergyJ: Double
    public var aneEnergyJ: Double
    public var interruptWakeups: Double
    public var idleWakeups: Double
    public var instructions: Double, cycles: Double, pInstructions: Double, pCycles: Double
    public var bytesRead: Double, bytesWritten: Double
    public var footprint: Double        // 当前值，字节；不参与相减
    public var cpuBilledToMe: Double, cpuBilledToOthers: Double     // J
    public var gpuBilledToMe: Double, gpuBilledToOthers: Double     // J

    public static let zero = CoalitionUsage(cpuTime: 0, cpuPTime: 0, energyJ: 0, gpuTime: 0, gpuEnergyJ: 0, aneEnergyJ: 0,
                                            interruptWakeups: 0, idleWakeups: 0, instructions: 0, cycles: 0, pInstructions: 0,
                                            pCycles: 0, bytesRead: 0, bytesWritten: 0, footprint: 0,
                                            cpuBilledToMe: 0, cpuBilledToOthers: 0, gpuBilledToMe: 0, gpuBilledToOthers: 0)

    init(_ u: csys_coal_usage) {
        cpuTime = Clock.seconds(ticks: u.cpu_time); cpuPTime = Clock.seconds(ticks: u.cpu_ptime)
        energyJ = Double(u.energy) / 1e9; gpuTime = Double(u.gpu_time) / 1e9
        gpuEnergyJ = Double(u.gpu_energy_nj) / 1e9; aneEnergyJ = Double(u.ane_energy_nj) / 1e9
        interruptWakeups = Double(u.interrupt_wakeups); idleWakeups = Double(u.platform_idle_wakeups)
        instructions = Double(u.cpu_instructions); cycles = Double(u.cpu_cycles)
        pInstructions = Double(u.cpu_pinstructions); pCycles = Double(u.cpu_pcycles)
        bytesRead = Double(u.bytesread); bytesWritten = Double(u.byteswritten)
        footprint = Double(u.phys_footprint)
        cpuBilledToMe = Double(u.energy_billed_to_me) / 1e9; cpuBilledToOthers = Double(u.energy_billed_to_others) / 1e9
        gpuBilledToMe = Double(u.gpu_energy_nj_billed_to_me) / 1e9; gpuBilledToOthers = Double(u.gpu_energy_nj_billed_to_others) / 1e9
    }

    public init(cpuTime: Double, cpuPTime: Double, energyJ: Double, gpuTime: Double, gpuEnergyJ: Double, aneEnergyJ: Double,
                interruptWakeups: Double, idleWakeups: Double, instructions: Double, cycles: Double, pInstructions: Double,
                pCycles: Double, bytesRead: Double, bytesWritten: Double, footprint: Double,
                cpuBilledToMe: Double, cpuBilledToOthers: Double, gpuBilledToMe: Double, gpuBilledToOthers: Double) {
        self.cpuTime = cpuTime; self.cpuPTime = cpuPTime; self.energyJ = energyJ; self.gpuTime = gpuTime
        self.gpuEnergyJ = gpuEnergyJ; self.aneEnergyJ = aneEnergyJ; self.interruptWakeups = interruptWakeups
        self.idleWakeups = idleWakeups; self.instructions = instructions; self.cycles = cycles
        self.pInstructions = pInstructions; self.pCycles = pCycles; self.bytesRead = bytesRead
        self.bytesWritten = bytesWritten; self.footprint = footprint; self.cpuBilledToMe = cpuBilledToMe
        self.cpuBilledToOthers = cpuBilledToOthers; self.gpuBilledToMe = gpuBilledToMe; self.gpuBilledToOthers = gpuBilledToOthers
    }

    /// 两次累计值之差；计数器只增不减，出现负数（应用组 id 被复用）按 0 算。footprint 取新值
    /// 两组相加（同一个键下的几个应用组合成一行）；footprint 也相加
    public func plus(_ o: CoalitionUsage) -> CoalitionUsage {
        CoalitionUsage(cpuTime: cpuTime + o.cpuTime, cpuPTime: cpuPTime + o.cpuPTime, energyJ: energyJ + o.energyJ, gpuTime: gpuTime + o.gpuTime,
                       gpuEnergyJ: gpuEnergyJ + o.gpuEnergyJ, aneEnergyJ: aneEnergyJ + o.aneEnergyJ, interruptWakeups: interruptWakeups + o.interruptWakeups,
                       idleWakeups: idleWakeups + o.idleWakeups, instructions: instructions + o.instructions, cycles: cycles + o.cycles,
                       pInstructions: pInstructions + o.pInstructions, pCycles: pCycles + o.pCycles, bytesRead: bytesRead + o.bytesRead,
                       bytesWritten: bytesWritten + o.bytesWritten, footprint: footprint + o.footprint,
                       cpuBilledToMe: cpuBilledToMe + o.cpuBilledToMe, cpuBilledToOthers: cpuBilledToOthers + o.cpuBilledToOthers,
                       gpuBilledToMe: gpuBilledToMe + o.gpuBilledToMe, gpuBilledToOthers: gpuBilledToOthers + o.gpuBilledToOthers)
    }

    public func minus(_ p: CoalitionUsage) -> CoalitionUsage {
        func d(_ a: Double, _ b: Double) -> Double { max(0, a - b) }
        return CoalitionUsage(cpuTime: d(cpuTime, p.cpuTime), cpuPTime: d(cpuPTime, p.cpuPTime), energyJ: d(energyJ, p.energyJ),
                              gpuTime: d(gpuTime, p.gpuTime), gpuEnergyJ: d(gpuEnergyJ, p.gpuEnergyJ), aneEnergyJ: d(aneEnergyJ, p.aneEnergyJ),
                              interruptWakeups: d(interruptWakeups, p.interruptWakeups), idleWakeups: d(idleWakeups, p.idleWakeups),
                              instructions: d(instructions, p.instructions), cycles: d(cycles, p.cycles),
                              pInstructions: d(pInstructions, p.pInstructions), pCycles: d(pCycles, p.pCycles),
                              bytesRead: d(bytesRead, p.bytesRead), bytesWritten: d(bytesWritten, p.bytesWritten), footprint: footprint,
                              cpuBilledToMe: d(cpuBilledToMe, p.cpuBilledToMe), cpuBilledToOthers: d(cpuBilledToOthers, p.cpuBilledToOthers),
                              gpuBilledToMe: d(gpuBilledToMe, p.gpuBilledToMe), gpuBilledToOthers: d(gpuBilledToOthers, p.gpuBilledToOthers))
    }
}

/// 列出所有进程、按应用组分组，读每组的累计账。只做读取，相减和归组规则在 AppPower 里
public enum Coalitions {
    public static var available: Bool { csys_coalition_available() != 0 }

    public struct Snapshot: Sendable {
        /// 应用组 id -> 组里的进程号
        public var members: [UInt64: [Int32]]
        /// 应用组 id -> 累计账
        public var usage: [UInt64: CoalitionUsage]
        /// 读取时刻（Clock.uptime，秒）
        public var t: Double
    }

    public static func pids() -> [Int32] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var buf = [Int32](repeating: 0, count: Int(n) + 256)
        let got = buf.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return Array(buf.prefix(Int(max(0, got)))).filter { $0 > 0 }
    }

    public static func coalition(of pid: Int32) -> UInt64? {
        let c = csys_pid_coalition(pid)
        return c == 0 ? nil : c
    }

    public static func usage(_ cid: UInt64) -> CoalitionUsage? {
        var u = csys_coal_usage()
        return csys_coalition_usage(cid, &u) == 0 ? CoalitionUsage(u) : nil
    }

    public static func snapshot() -> Snapshot {
        var members: [UInt64: [Int32]] = [:]
        for pid in pids() {
            if let c = coalition(of: pid) { members[c, default: []].append(pid) }
        }
        var usage: [UInt64: CoalitionUsage] = [:]
        for c in members.keys { if let u = Self.usage(c) { usage[c] = u } }
        return Snapshot(members: members, usage: usage, t: Clock.uptime)
    }
}

/// 应用组累计账 -> 每个周期的增量（方案 §2.3）。应用组 id 开机起单调递增：
/// - 第一次、重建基线后的第一次：只记基线，不出增量（睡前攒了几小时的能耗不会灌进一个周期）
/// - 上次见过的组：这次 − 上次（计数回退取 0）
/// - id 比上次见过的最大 id 还大：这个周期里新建的，从 0 计
/// - id 不大却不在上次的快照里（枚举时的竞争）：只记基线
/// - 上次有这次没有（整组退出）：最后一段读不到，留在电源轨读数里，落进“未列出”
public struct CoalitionTracker: Sendable {
    private var last: [UInt64: CoalitionUsage]?
    private var maxSeen: UInt64 = 0

    public init() {}

    /// 下一次只记基线（睡眠唤醒后）
    public mutating func dropBaseline() { last = nil }

    /// 喂一份累计值，返回这一周期各组的增量；只记基线时返回 nil
    public mutating func feed(_ usage: [UInt64: CoalitionUsage]) -> [UInt64: CoalitionUsage]? {
        defer {
            last = usage
            maxSeen = max(maxSeen, usage.keys.max() ?? 0)
        }
        guard let prev = last else { return nil }
        var out: [UInt64: CoalitionUsage] = [:]
        for (cid, u) in usage {
            if let p = prev[cid] { out[cid] = u.minus(p) }
            else if cid > maxSeen { out[cid] = u.minus(.zero) }
        }
        return out
    }
}
