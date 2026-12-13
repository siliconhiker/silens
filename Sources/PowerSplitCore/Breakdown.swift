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

    public static func split(smc: [String: Double], usb usbOut: Double, profile: ChipProfile) -> Breakdown? {
        guard let main = smc[profile.keys.main],
              let total = profile.keys.total.lazy.compactMap({ smc[$0] }).first else { return nil }
        let acIn = profile.keys.acInput.flatMap { smc[$0] } ?? 0
        let ac = acIn > 0.5 || (profile.keys.battery.flatMap { smc[$0] }.map { $0 < 0.5 } ?? false)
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
    public var name: String
    /// measured 实测 / inferred 推断 / diff 差值
    public var source: String
    public var note: String?

    public static func all(_ p: ChipProfile) -> [Part] {
        p.blocks.map { Part(id: $0.id, name: $0.name, source: $0.source, note: $0.note) } + [
            Part(id: "rails_other", name: "其他有读数的部件", source: "measured", note: "有读数、但还没对出归属的电源轨之和"),
            Part(id: "rest", name: "主轨其余", source: "diff", note: p.notes.rest),
            Part(id: "usb", name: "USB-C 向外供电", source: "measured", note: "电池管理芯片报的各口输出功率"),
            Part(id: "off", name: "其他", source: "diff", note: p.notes.off),
        ]
    }
}

/// 历史里的一行：一个采样周期（默认 5 秒）的平均
public struct PowerRow: Codable, Sendable {
    public var ts: Double
    public var total, main, off, usb, railsOther, rest: Double
    public var ac: Bool
    public var bright: Double?
    public var blocks: [Double]

    public init(ts: Double, b: Breakdown, bright: Double?) {
        self.ts = ts; total = b.total; main = b.main; off = b.off; usb = b.usb
        railsOther = b.railsOther; rest = b.rest; ac = b.ac; self.bright = bright; blocks = b.blocks
    }

    /// 按 Part.all 的顺序取各块
    public func parts() -> [Double] { blocks + [railsOther, rest, usb, off] }
}
