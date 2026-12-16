import Foundation

/// 一个时刻的整机功耗分解。是一棵三层的树，每一层的来源不同：
///
///     整机（实测）
///     ├─ 主电源轨（实测）
///     │   ├─ 各路已测的电源轨（实测；哪一路供哪个模块是按负载对出来的）→ blocks + railsOther
///     │   └─ 主轨其余（差值）= 主轨 − 各路之和：SSD、无线、降压转换的损耗
///     ├─ USB-C 向外供电（实测）
///     └─ 其他（差值）= 整机 − 主轨 − USB：主要是屏幕
///
/// “差值”的意思是没有传感器直接量它，是两个实测相减。所以两头的误差都会落进去。
public struct Breakdown: Sendable, Equatable {
    public var total: Double
    public var main: Double
    public var off: Double
    public var usb: Double
    public var ac: Bool
    /// 和 profile.blocks 一一对应
    public var blocks: [Double]
    /// 有读数但没对出归属的电源轨之和
    public var railsOther: Double
    public var rest: Double

    /// 主轨之外的两份估算损耗：接着电源（src ≠ 0，正在充电也算）时的输入端转换损耗、USB-C 口上有设备时的升压损耗。
    /// 都没有传感器，按芯片配置里的经验值估算；两者合计不超过“整机 − 主轨 − USB”本身（“其他”为负时都是 0）。
    /// 充电时适配器输入大于整机（多出的是充进电池的），输入损耗按两者里大的估算。和看板 pwSummary 同一个算法。返回（升压损耗，输入损耗）
    public static func lossEstimates(total: Double, off: Double, usb: Double, src: Int, acIn: Double? = nil, profile: ChipProfile) -> (usb: Double, ac: Double) {
        var ac = 0.0, boost = 0.0
        if src != 0, let l = profile.acInputLoss { ac = max(0, l.perWatt * (max(total, acIn ?? 0) - l.freeBelowWatts)) }
        if usb > 0.05, let b = profile.usbBoostLossWatts { boost = b }
        let sum = ac + boost
        guard sum > 0 else { return (0, 0) }
        let scale = min(1, max(0, off) / sum)
        return (boost * scale, ac * scale)
    }

    /// external：电量计的 ExternalConnected（接着电源，含充电）。适配器输入读数偶尔短暂为 0 时靠它补判；不知道就传 nil。
    /// 以前用“电池端功率键小于 0.5 W”补判，但 M5 的 PPBR 接电源时也有 0.6–1.3 W 零点偏置，永远判不出来，已去掉
    public static func split(smc: [String: Double], usb usbOut: Double, profile: ChipProfile, external: Bool? = nil) -> Breakdown? {
        guard let main = smc[profile.keys.main],
              let total = profile.keys.total.lazy.compactMap({ smc[$0] }).first else { return nil }
        let acIn = profile.keys.acInput.flatMap { smc[$0] } ?? 0
        let ac = acIn > 0.5 || external == true
        let rails = smc.filter { profile.isRail($0.key) }
        // 外设从主轨之外取电，不扣掉就会算进“其他”。升压的损耗没有读数，还留在“其他”里
        let usb = min(usbOut, max(0, total - main))
        let blocks = profile.blocks.map { b in b.keys.reduce(0) { $0 + (rails[$1] ?? 0) } }
        let named = Set(profile.blocks.flatMap(\.keys))
        let other = rails.filter { !named.contains($0.key) }.values.reduce(0, +)
        return Breakdown(total: total, main: main, off: total - main - usb, usb: usb, ac: ac, blocks: blocks,
                         railsOther: other, rest: main - rails.values.reduce(0, +))
    }
}

/// 堆叠图和归因表里的一“块”。前面是芯片配置里的各模块，后面四个是所有芯片都有的固定块
public struct Part: Identifiable, Sendable, Hashable {
    public var id: String
    public var name: LocalizedText
    /// measured 实测 / inferred 推断 / diff 差值 / estimate 估算
    public var source: String
    public var note: LocalizedText?

    public static func all(_ p: ChipProfile) -> [Part] {
        p.blocks.map { Part(id: $0.id, name: $0.title, source: $0.source, note: $0.help) } + [
            Part(id: "rails_other", name: L("其他有读数的部件", "Other metered parts"), source: "measured",
                 note: L("有读数、但还没对出归属的电源轨之和", "Sum of the power rails that have readings but haven't been matched to a part yet")),
            Part(id: "rest", name: L("主轨其余", "Rest of main rail"), source: "diff", note: p.notes.restT),
            Part(id: "usb", name: L("USB-C 向外供电", "USB-C power out"), source: "measured",
                 note: L("电池管理芯片报的各口输出功率", "Output power of each port, as reported by the battery management chip")),
            Part(id: "usb_loss", name: L("USB-C 升压损耗", "USB-C boost loss"), source: "estimate",
                 note: L("口上有设备取电时给外设升压的损耗，没有读数，按固定值估算", "Loss from boosting voltage for a device drawing power from a port. Not metered; estimated as a fixed value")),
            Part(id: "ac_loss", name: L("电源输入损耗", "Power input loss"), source: "estimate",
                 note: L("接电源时整机是在适配器输入一侧量的，多了一级输入端转换（充电时还有充电电路的损耗）。没有读数，按整机功率和适配器输入里大的那个估算",
                         "On AC the whole-machine reading is taken on the adapter input side, which adds one input conversion stage (plus the charging circuit's loss while charging). Not metered; estimated from the larger of total power and adapter input")),
            Part(id: "off", name: L("其他", "Other"), source: "diff", note: p.notes.offT),
        ]
    }
}

/// 原始数据里的一行：一个分摊周期（平时 30 秒，取证时 5 秒）的平均。所有对原始数据的统计都要按 dt 加权
public struct PowerRow: Codable, Sendable {
    /// 周期结束时刻（墙上时间，给人看、按小时分组用）
    public var ts: Double
    /// 周期真实时长（单调时钟量的），秒
    public var dt: Double
    public var total, main, off, usb, railsOther, rest: Double
    /// 0 用电池，1 接电源不在充电，2 正在充电
    public var src: Int
    public var bright: Double?
    public var blocks: [Double]
    /// 取证节奏下的行
    public var forensic: Bool
    public var builtinOn: Bool
    public var externalOn: Bool
    public var attended: Bool
    /// 这个周期里分到功率的 App（≥ 0.01 W），按功率从大到小
    public var apps: [AppRecord]
    /// 分摊里记到“系统和读不到的进程”和“空闲底数”的功率
    public var sysW: Double
    public var idleW: Double
    /// 从“其他”里拆出来的两份估算损耗（off 已经扣掉了它们）
    public var usbLoss: Double?
    public var acLoss: Double?
    /// 适配器输入功率
    public var acIn: Double?
    /// 0.3 起：sysW 是“未列出”（分不下去的，含不落盘的临时行），idleW 是四路的底数；这里是各路底数和来源
    public var floors: [String: Double]?
    public var floorSrc: String?

    public var ac: Bool { src != 0 }
    public var start: Double { ts - dt }

    public init(ts: Double, dt: Double, b: Breakdown, src: Int, bright: Double?, forensic: Bool = false, builtinOn: Bool = true,
                externalOn: Bool = false, attended: Bool = true, apps: [AppRecord] = [], sysW: Double = 0, idleW: Double = 0) {
        self.ts = ts; self.dt = dt; total = b.total; main = b.main; off = b.off; usb = b.usb
        railsOther = b.railsOther; rest = b.rest; self.src = src; self.bright = bright; blocks = b.blocks
        self.forensic = forensic; self.builtinOn = builtinOn; self.externalOn = externalOn; self.attended = attended
        self.apps = apps; self.sysW = sysW; self.idleW = idleW
    }

    /// 按 Part.all 的顺序取各块
    public func parts() -> [Double] { blocks + [railsOther, rest, usb, usbLoss ?? 0, acLoss ?? 0, off] }
}

extension Array where Element == PowerRow {
    /// 落在 [a, b) 里的行，按 dt 加权平均。没有行返回 nil
    public func weightedMean(_ a: Double, _ b: Double, _ f: (PowerRow) -> Double) -> Double? {
        var sum = 0.0, w = 0.0
        for r in self where r.ts > a && r.ts <= b { sum += f(r) * r.dt; w += r.dt }
        return w > 0 ? sum / w : nil
    }
}
