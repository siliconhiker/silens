import Foundation

/// Overview 卡片一下方的“看得见的 App / 其余”两份汇总（和看板 apppower.groups_summary 同一个算法）：
/// 各自的 CPU 占用、P / E 簇 IPC、空闲唤醒，和 CPU 占用最多的那一组。
/// 全部应用组的 CPU 加起来约等于各核实际总占用，差的那一点是内核和中断，算进“其余”。纯函数。
public enum GroupsSummary {
    public struct Group: Sendable {
        public var key: String, name: String
        /// 有 Dock 图标的 App（activationPolicy == .regular）
        public var visible: Bool
        public var cpuPct: Double, gpuPct: Double, aneW: Double
        public var instructions: Double, cycles: Double, pInstructions: Double, pCycles: Double
        public var idleWakeupsPerSec: Double
        public init(key: String, name: String, visible: Bool, cpuPct: Double, gpuPct: Double, aneW: Double,
                    instructions: Double, cycles: Double, pInstructions: Double, pCycles: Double, idleWakeupsPerSec: Double) {
            self.key = key; self.name = name; self.visible = visible; self.cpuPct = cpuPct; self.gpuPct = gpuPct; self.aneW = aneW
            self.instructions = instructions; self.cycles = cycles; self.pInstructions = pInstructions; self.pCycles = pCycles
            self.idleWakeupsPerSec = idleWakeupsPerSec
        }
    }

    public struct Side: Sendable, Equatable {
        public var count: Int
        public var cpuPct: Double
        /// 只算进了应用组的部分（“其余”那份的 cpuPct 还加上了内核和中断）
        public var groupsCPUPct: Double
        public var ipcP: Double?, ipcE: Double?
        public var idleWakeupsPerSec: Double
        public var topKey: String?, topName: String?, topCPUPct: Double?, topGPUPct: Double?, topANEW: Double?
    }

    public struct Output: Sendable, Equatable {
        public var visible: Side, rest: Side
        public var gpuPct: Double, aneW: Double, groupsCPUPct: Double, totalCPUPct: Double
    }

    /// 周期数少于这个时 IPC 不可信
    static let minCycles = 1e7

    public static func run(_ groups: [Group], totalCPUPct: Double) -> Output {
        func side(_ gs: [Group]) -> Side {
            let ins = gs.reduce(0) { $0 + $1.instructions }, cyc = gs.reduce(0) { $0 + $1.cycles }
            let pins = gs.reduce(0) { $0 + $1.pInstructions }, pcyc = gs.reduce(0) { $0 + $1.pCycles }
            let cpu = gs.reduce(0) { $0 + $1.cpuPct }
            let top = gs.max { $0.cpuPct < $1.cpuPct }
            return Side(count: gs.count, cpuPct: cpu, groupsCPUPct: cpu,
                        ipcP: pcyc > minCycles ? pins / pcyc : nil,
                        ipcE: cyc - pcyc > minCycles ? (ins - pins) / (cyc - pcyc) : nil,
                        idleWakeupsPerSec: gs.reduce(0) { $0 + $1.idleWakeupsPerSec },
                        topKey: top?.key, topName: top?.name, topCPUPct: top?.cpuPct, topGPUPct: top?.gpuPct, topANEW: top?.aneW)
        }
        let vis = side(groups.filter(\.visible))
        var inv = side(groups.filter { !$0.visible })
        inv.cpuPct = max(inv.cpuPct, totalCPUPct - vis.cpuPct)
        return Output(visible: vis, rest: inv, gpuPct: groups.reduce(0) { $0 + $1.gpuPct }, aneW: groups.reduce(0) { $0 + $1.aneW },
                      groupsCPUPct: groups.reduce(0) { $0 + $1.cpuPct }, totalCPUPct: totalCPUPct)
    }
}
