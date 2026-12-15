import Foundation

/// 一个点（平时 5 秒）里的散热与降频数据，和看板 /api/thermal 的列一一对应（方案 §4.5）
public struct ThermalPoint: Codable, Sendable, Equatable {
    /// 热压力等级（Thermal.levels 的下标）
    public var level: Int?
    public var pGHz: Double?, pCap: Double?, pBusy: Double?
    public var eGHz: Double?, eCap: Double?, eBusy: Double?
    /// 平均同时有几个核在跑
    public var pCores: Double?, eCores: Double?
    public var gpuBusy: Double?, gpuGHz: Double?, gpuUse: Double?
    public var tP: Double?, tE: Double?, tSkin: Double?, tPalm: Double?, tBatt: Double?, tGpu: Double?, tAne: Double?
    public init() {}

    /// 芯片配置里温度分组的名字 -> 字段
    public static let tempGroups: [(String, WritableKeyPath<ThermalPoint, Double?>)] = [
        ("cpuP", \.tP), ("cpuE", \.tE), ("skin", \.tSkin), ("palm", \.tPalm), ("battery", \.tBatt), ("gpu", \.tGpu), ("ane", \.tAne),
    ]
}

/// 一个点：功率分解、亮度、屏幕、电源状态、散热、CLPC 模型功率、带宽、磁盘和网络速率。带真实 dt，后面一律按 dt 加权
public struct PointRow: Codable, Sendable {
    /// 点结束时刻（墙上时间）
    public var ts: Double
    /// 真实时长（单调时钟），秒
    public var dt: Double
    /// 0 用电池，1 接电源不在充电，2 正在充电
    public var src: Int
    public var total: Double, main: Double, off: Double, usb: Double, railsOther: Double, rest: Double
    /// 按芯片配置 blocks 的顺序
    public var blocks: [Double]
    public var usbLoss: Double?, acLoss: Double?
    /// 适配器输入功率
    public var acIn: Double?
    public var bright: Double?
    public var builtinOn: Bool, externalOn: Bool
    public var th: ThermalPoint
    /// CLPC 模型功率，W：cpu gpu ane dram dcs pkg
    public var clpc: [String: Double]?
    /// 内存读写带宽，GB/s
    public var memRead: Double?, memWrite: Double?
    /// 磁盘、网络速率，字节/秒
    public var diskRead: Double?, diskWrite: Double?, netRx: Double?, netTx: Double?
    /// 片上各域功率（M1 的 PMP Energy Counters），W
    public var pmp: [String: Double]?

    public var screenOn: Bool { builtinOn || externalOn }
    public var start: Double { ts - dt }
    /// 按 Part.all 的顺序取各块
    public func parts() -> [Double] { blocks + [railsOther, rest, usb, usbLoss ?? 0, acLoss ?? 0, off] }

    public init(ts: Double, dt: Double, src: Int, b: Breakdown, usbLoss: Double?, acLoss: Double?, acIn: Double?, bright: Double?,
                builtinOn: Bool, externalOn: Bool, th: ThermalPoint = .init()) {
        self.ts = ts; self.dt = dt; self.src = src
        total = b.total; main = b.main; off = b.off; usb = b.usb; railsOther = b.railsOther; rest = b.rest; blocks = b.blocks
        self.usbLoss = usbLoss; self.acLoss = acLoss; self.acIn = acIn; self.bright = bright
        self.builtinOn = builtinOn; self.externalOn = externalOn; self.th = th
    }
}

extension Array where Element == PointRow {
    /// 按 dt 加权的平均；f 返回 nil 的点不计（分母也不算它的秒数）。没有有效点返回 nil
    public func mean(_ f: (PointRow) -> Double?) -> Double? {
        var s = 0.0, w = 0.0
        for p in self { if let v = f(p), v.isFinite { s += v * p.dt; w += p.dt } }
        return w > 0 ? s / w : nil
    }

    public var seconds: Double { reduce(0) { $0 + $1.dt } }

    /// 把一段点合成一行“周期平均”的分解：各块、整机、主轨、其他等按 dt 加权
    public func meanBreakdown() -> (b: Breakdown, usbLoss: Double?, acLoss: Double?, acIn: Double?, bright: Double?)? {
        guard let first = first, seconds > 0 else { return nil }
        let n = first.blocks.count
        let blocks = (0..<n).map { i in mean { $0.blocks.count == n ? $0.blocks[i] : nil } ?? 0 }
        let b = Breakdown(total: mean { $0.total } ?? 0, main: mean { $0.main } ?? 0, off: mean { $0.off } ?? 0, usb: mean { $0.usb } ?? 0,
                          ac: last!.src != 0, blocks: blocks, railsOther: mean { $0.railsOther } ?? 0, rest: mean { $0.rest } ?? 0)
        return (b, mean { $0.usbLoss }, mean { $0.acLoss }, mean { $0.acIn }, mean { $0.bright })
    }

    /// 这一段 CLPC 模型功率的加权平均；有一个点读不到就整段算读不到（分母要么全有、要么走护栏 1）
    public func meanCLPC(_ name: String) -> Double? {
        guard !isEmpty, allSatisfy({ $0.clpc?[name] != nil }) else { return nil }
        return mean { $0.clpc?[name] }
    }

    /// 底数用的样本：每个点一份
    public func floorSamples(profile: ChipProfile) -> [Floors.Sample] {
        map { p in
            var v: [Floors.Key: Double] = [.rest: p.rest, .railsOther: p.railsOther]
            for (i, blk) in profile.blocks.enumerated() where i < p.blocks.count {
                if let k = Floors.Key(rawValue: blk.id) { v[k, default: 0] += p.blocks[i] }
            }
            return Floors.Sample(seconds: p.dt, values: v, pCores: p.th.pCores, eCores: p.th.eCores, gpuUse: p.th.gpuUse ?? p.th.gpuBusy,
                                 screenOn: p.screenOn)
        }
    }

    /// 降频判定用的样本
    public var clampSamples: [Thermal.ClampSample] {
        map { Thermal.ClampSample(end: $0.ts, dt: $0.dt, pCores: $0.th.pCores, eCap: $0.th.eCap, eCores: $0.th.eCores) }
    }
}

extension Store.Minute {
    /// 把一个点按和各分钟重叠的秒数拆进分钟表（方案 §7.3）。nP：P 核个数，“P 簇占满”= 平均 ≥ 0.75 × nP 个核在跑
    public static func add(_ p: PointRow, to minutes: inout [Int: Store.Minute], blockIDs: [String], nP: Int) {
        var t = p.start
        while t < p.ts - 1e-6 {
            let m = Int((t / 60).rounded(.down))
            let end = min(p.ts, Double(m + 1) * 60)
            let sec = end - t
            t = end
            guard sec > 0 else { continue }
            var x = minutes[m] ?? Store.Minute()
            x.awake += sec
            if let l = p.th.level { x.levelMax = max(x.levelMax ?? l, l) }
            for (i, id) in blockIDs.enumerated() where i < p.blocks.count { x.add(id, p.blocks[i], sec) }
            x.add("total", p.total, sec); x.add("main", p.main, sec); x.add("off", p.off, sec); x.add("usb", p.usb, sec)
            x.add("rails_other", p.railsOther, sec); x.add("rest", p.rest, sec)
            x.add("usb_loss", p.usbLoss, sec); x.add("ac_loss", p.acLoss, sec); x.add("ac_in", p.acIn, sec); x.add("bright", p.bright, sec)
            let th = p.th
            for (k, v) in [("p_ghz", th.pGHz), ("p_cap", th.pCap), ("p_busy", th.pBusy), ("e_ghz", th.eGHz), ("e_cap", th.eCap), ("e_busy", th.eBusy),
                           ("p_cores", th.pCores), ("e_cores", th.eCores), ("gpu_busy", th.gpuBusy), ("gpu_ghz", th.gpuGHz), ("gpu_use", th.gpuUse),
                           ("t_p", th.tP), ("t_e", th.tE), ("t_skin", th.tSkin), ("t_palm", th.tPalm), ("t_batt", th.tBatt), ("t_gpu", th.tGpu), ("t_ane", th.tAne)] {
                x.add(k, v, sec)
            }
            for (k, v) in p.clpc ?? [:] { x.add("clpc_" + k, v, sec) }
            for (k, v) in p.pmp ?? [:] { x.add("pmp_" + k, v, sec) }
            x.add("mem_rd", p.memRead, sec); x.add("mem_wr", p.memWrite, sec)
            x.add("disk_r", p.diskRead, sec); x.add("disk_w", p.diskWrite, sec); x.add("net_rx", p.netRx, sec); x.add("net_tx", p.netTx, sec)
            if p.screenOn { x.on += sec }
            x.src[String(p.src), default: 0] += sec
            if let l = p.th.level {
                var v = x.lv[String(l)] ?? [0, 0, 0, 0, 0, 0]
                v[0] += sec; v[5] += p.total * sec
                if nP > 0, let c = p.th.pCores, c >= 0.75 * Double(nP) {
                    v[1] += sec
                    if let g = p.th.pGHz { v[2] += g * sec }
                    if let cap = p.th.pCap { v[3] += cap * sec; v[4] += sec }
                }
                x.lv[String(l)] = v
            }
            minutes[m] = x
        }
    }

    /// 底数用的样本：每分钟一份（权重是醒着的秒数，Floors 里封顶 60）
    public func floorSample(blockIDs: [String]) -> Floors.Sample? {
        guard awake > 0 else { return nil }
        var v: [Floors.Key: Double] = [:]
        for id in blockIDs { if let k = Floors.Key(rawValue: id), let x = mean(id) { v[k, default: 0] += x } }
        if let x = mean("rest") { v[.rest] = x }
        if let x = mean("rails_other") { v[.railsOther] = x }
        return Floors.Sample(seconds: awake, values: v, pCores: mean("p_cores"), eCores: mean("e_cores"), gpuUse: mean("gpu_use") ?? mean("gpu_busy"),
                             screenOn: on / awake > 0.5)
    }
}

extension Store.Minute {
    /// 一分钟当作一行（6 小时以前的曲线、跳变、对比用）：各块取这一分钟的平均，没有逐 App 记录。醒着不到 1 秒的分钟不出行
    public func asRow(minute m: Int, blockIDs: [String]) -> PowerRow? {
        guard awake >= 1, let total = mean("total") else { return nil }
        let src = Int(self.src.max { $0.value < $1.value }?.key ?? "0") ?? 0
        let b = Breakdown(total: total, main: mean("main") ?? 0, off: mean("off") ?? 0, usb: mean("usb") ?? 0, ac: src != 0,
                          blocks: blockIDs.map { mean($0) ?? 0 }, railsOther: mean("rails_other") ?? 0, rest: mean("rest") ?? 0)
        var r = PowerRow(ts: Double(m + 1) * 60, dt: min(60, awake), b: b, src: src, bright: mean("bright"))
        r.usbLoss = mean("usb_loss"); r.acLoss = mean("ac_loss"); r.acIn = mean("ac_in")
        return r
    }
}
