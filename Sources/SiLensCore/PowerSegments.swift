import Foundation

/// Overview 的“功率拆解”：把整机分成三段，加起来等于整机（和看板 pwSummary / segRow 同一个算法）。
/// - 底数：这个亮度下什么都不干也要的电 = 计算部件的底数 + 内存底数 + 主轨其余底数 + 屏幕等（“其他”扣掉两份估算损耗）
/// - 随负载：超过底数的部分，关掉 App 能省的在这里
/// - 外部：USB-C 对外供电（含升压损耗）、电源输入损耗
/// 纯函数，一个点算一次；时间窗里的 Wh 是每个点的结果乘 dt 再加起来。
public enum PowerSegments {
    /// 一个点（或几个点的平均）里要用的读数，W
    public struct Input: Sendable {
        public var total: Double
        /// 各模块（按 block id）的功率：cpu_p cpu_e sram gpu dram ssd…
        public var blocks: [String: Double]
        /// 没归到模块的电源轨之和
        public var railsOther: Double
        /// 主轨其余
        public var rest: Double
        /// 整机 − 主轨 − USB 对外供电
        public var off: Double
        public var usb: Double
        public var acIn: Double?
        /// 0 用电池 / 1 接电源不充 / 2 正在充电
        public var src: Int
        public init(total: Double, blocks: [String: Double], railsOther: Double, rest: Double, off: Double, usb: Double, acIn: Double?, src: Int) {
            self.total = total; self.blocks = blocks; self.railsOther = railsOther; self.rest = rest; self.off = off
            self.usb = usb; self.acIn = acIn; self.src = src
        }
    }

    public struct Output: Sendable, Equatable {
        public var baseCompute: Double, baseDram: Double, baseRest: Double, screen: Double
        public var loadCompute: Double, loadDram: Double, loadRest: Double
        public var usb: Double, usbLoss: Double, acLoss: Double
        public var base: Double { baseCompute + baseDram + baseRest + screen }
        public var external: Double { usb + usbLoss + acLoss }
        /// 整机 − 底数 − 外部（不小于 0）
        public var load: Double
    }

    static let computeIDs = ["cpu_p", "cpu_e", "sram", "gpu"]

    /// floors 的键：cpu_p cpu_e sram gpu dram rest rails_other（Floors.Key 的 rawValue）
    public static func split(_ i: Input, floors: [String: Double], profile: ChipProfile?) -> Output {
        let ids = Set(profile?.blockIDs ?? [])
        let fl = { (k: String, v: Double) in min(floors[k] ?? 0, max(0, v)) }
        let loss = profile.map { Breakdown.lossEstimates(total: i.total, off: i.off, usb: i.usb, src: i.src, acIn: i.acIn, profile: $0) } ?? (usb: 0, ac: 0)
        let screen = max(0, i.off - loss.usb - loss.ac)
        let hasProfile = profile != nil
        let baseCompute = hasProfile
            ? computeIDs.filter(ids.contains).reduce(0) { $0 + fl($1, i.blocks[$1] ?? 0) }
            : fl("rails_other", i.railsOther)
        let hasDram = ids.contains("dram")
        let baseDram = hasDram ? fl("dram", i.blocks["dram"] ?? 0) : 0
        let baseRest = fl("rest", i.rest)
        // 计算 = 各模块里除了内存的部分（CPU、GPU、SSD…）加上没归到模块的电源轨
        let compute = i.blocks.filter { $0.key != "dram" }.values.reduce(0, +) + i.railsOther
        let external = i.usb + loss.usb + loss.ac
        let base = baseCompute + baseDram + baseRest + screen
        return Output(baseCompute: baseCompute, baseDram: baseDram, baseRest: baseRest, screen: screen,
                      loadCompute: max(0, compute - baseCompute), loadDram: hasDram ? max(0, (i.blocks["dram"] ?? 0) - baseDram) : 0,
                      loadRest: max(0, i.rest - baseRest), usb: i.usb, usbLoss: loss.usb, acLoss: loss.ac,
                      load: max(0, i.total - base - external))
    }
}
