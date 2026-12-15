import Foundation

/// “散热与降频”用的数据：曲线的格子、各热压力等级下的表现、最近 30 秒的卡片。
/// 6 小时以内用 5 秒点，更早的用分钟表；两种来源先转成同一种 Sample。纯函数（和看板 thBuckets / thSummary 同口径）
public enum ThermalSeries {
    public enum Key: String, CaseIterable, Sendable {
        case pGHz = "p_ghz", eGHz = "e_ghz", pCap = "p_cap", eCap = "e_cap", pCores = "p_cores", eCores = "e_cores"
        case tP = "t_p", tE = "t_e", tGpu = "t_gpu", tAne = "t_ane", tSkin = "t_skin", tPalm = "t_palm", tBatt = "t_batt"
        case total, cpuP = "cpu_p", cpuE = "cpu_e"
    }

    /// 一段时间（一个点或一分钟）：结束时刻、醒着的秒数、等级（分钟取最高）、各量的平均
    public struct Sample: Sendable {
        public var ts: Double, dt: Double
        public var level: Int?
        public var v: [Key: Double]
        public init(ts: Double, dt: Double, level: Int?, v: [Key: Double]) { self.ts = ts; self.dt = dt; self.level = level; self.v = v }
    }

    public static func sample(_ p: PointRow, blockIDs: [String]) -> Sample {
        let th = p.th
        var v: [Key: Double] = [.total: p.total]
        let pairs: [(Key, Double?)] = [(.pGHz, th.pGHz), (.eGHz, th.eGHz), (.pCap, th.pCap), (.eCap, th.eCap), (.pCores, th.pCores), (.eCores, th.eCores),
                                       (.tP, th.tP), (.tE, th.tE), (.tGpu, th.tGpu), (.tAne, th.tAne), (.tSkin, th.tSkin), (.tPalm, th.tPalm), (.tBatt, th.tBatt)]
        for (k, x) in pairs { if let x { v[k] = x } }
        if let i = blockIDs.firstIndex(of: "cpu_p"), i < p.blocks.count { v[.cpuP] = p.blocks[i] }
        if let i = blockIDs.firstIndex(of: "cpu_e"), i < p.blocks.count { v[.cpuE] = p.blocks[i] }
        return Sample(ts: p.ts, dt: p.dt, level: th.level, v: v)
    }

    /// 分钟表的一行；醒着不到 1 秒的分钟不算
    public static func sample(minute m: Int, _ x: Store.Minute) -> Sample? {
        guard x.awake >= 1 else { return nil }
        var v: [Key: Double] = [:]
        for k in Key.allCases { if let y = x.mean(k.rawValue) { v[k] = y } }
        return Sample(ts: Double(m + 1) * 60, dt: min(60, x.awake), level: x.levelMax, v: v)
    }

    /// 曲线的一格：各量按醒着的秒数加权平均，等级取最高。没有数据的格子是 nil（图上画成空白，表示睡眠）
    public struct Bucket: Sendable {
        public var ts: Double
        public var level: Int?
        public var v: [Key: Double]
    }

    /// 一个样本覆盖的时间段 [end − dt, end] 和各格的重叠秒数（格 i 是 [t0 + i·w, t0 + (i+1)·w)）。
    /// 分钟行一行 60 秒，格子比它窄时要摊到好几格，不能只落在结束时刻那一格（否则其余格子成了空白或 0）
    public static func overlaps(end: Double, dt: Double, t0: Double, w: Double, n: Int) -> [(Int, Double)] {
        let a = max(t0, end - max(dt, 0)), b = min(t0 + w * Double(n), end)
        guard n > 0, w > 0 else { return [] }
        if b <= a {     // dt 为 0 的点：落在它所在的那一格
            guard end > t0, end <= t0 + w * Double(n) else { return [] }
            return [(min(n - 1, Int((end - t0) / w)), 0)]
        }
        var out: [(Int, Double)] = []
        var i = max(0, Int((a - t0) / w))
        while i < n {
            let lo = t0 + Double(i) * w, hi = lo + w
            if lo >= b { break }
            let o = min(hi, b) - max(lo, a)
            if o > 1e-9 { out.append((i, o)) }
            i += 1
        }
        return out
    }

    public static func buckets(_ s: [Sample], from t0: Double, to t1: Double, count n: Int) -> [Bucket?] {
        guard n > 0, t1 > t0 else { return [] }
        let w = (t1 - t0) / Double(n)
        var sum = [[Key: (Double, Double)]](repeating: [:], count: n)
        var lv = [Int?](repeating: nil, count: n)
        for x in s {
            for (i, o) in overlaps(end: x.ts, dt: x.dt, t0: t0, w: w, n: n) {
                for (k, y) in x.v { let a = sum[i][k] ?? (0, 0); sum[i][k] = (a.0 + y * o, a.1 + o) }
                if let l = x.level { lv[i] = max(lv[i] ?? l, l) }
            }
        }
        return (0..<n).map { i in
            sum[i].isEmpty && lv[i] == nil ? nil
                : Bucket(ts: t0 + (Double(i) + 0.5) * w, level: lv[i], v: sum[i].compactMapValues { $0.1 > 0 ? $0.0 / $0.1 : nil })
        }
    }

    /// 一个热压力等级下的表现
    public struct LevelStat: Sendable, Equatable {
        public var level: Int
        /// 醒着的秒数
        public var seconds: Double
        /// P 簇占满（平均 ≥ 0.75 × P 核数个核在跑）的秒数，以及这时的平均频率、平均“用到的最高档”，GHz
        public var fullSeconds: Double
        public var fullGHz: Double?, fullCap: Double?
        /// 整机平均功率，W
        public var watts: Double?
    }

    /// 分钟表里按等级分开存的累计 lv：[秒数, 占满秒数, Σ GHz×秒, Σ 最高档×秒, 有最高档的秒数, Σ W×秒]。
    /// 点先按同样的办法折进一张临时的分钟表再算，两种来源口径一致
    public static func levelStats(points: [PointRow], minutes: [Store.Minute], blockIDs: [String], nP: Int) -> [LevelStat] {
        var tmp: [Int: Store.Minute] = [:]
        for p in points { Store.Minute.add(p, to: &tmp, blockIDs: blockIDs, nP: nP) }
        var acc: [Int: [Double]] = [:]
        for m in minutes + Array(tmp.values) {
            for (k, v) in m.lv {
                guard let l = Int(k), v.count >= 6 else { continue }
                var a = acc[l] ?? [0, 0, 0, 0, 0, 0]
                for i in 0..<6 { a[i] += v[i] }
                acc[l] = a
            }
        }
        return acc.keys.sorted().map { l in
            let a = acc[l]!
            return LevelStat(level: l, seconds: a[0], fullSeconds: a[1], fullGHz: a[1] > 0 ? a[2] / a[1] : nil,
                             fullCap: a[4] > 0 ? a[3] / a[4] : nil, watts: a[0] > 0 ? a[5] / a[0] : nil)
        }
    }

    /// 最近 sec 秒的卡片：频率和温度按 dt 加权平均，“用到的最高档”取最大，等级取最新
    public struct Tiles: Sendable, Equatable {
        public var level: Int?
        public var pGHz: Double?, pCap: Double?, eGHz: Double?, eCap: Double?, tSkin: Double?
    }

    public static func tiles(_ pts: [PointRow], seconds sec: Double = 30) -> Tiles? {
        guard let last = pts.last else { return nil }
        let r = pts.filter { $0.ts > last.ts - sec }
        func avg(_ f: (ThermalPoint) -> Double?) -> Double? {
            var s = 0.0, w = 0.0
            for p in r { if let x = f(p.th) { s += x * p.dt; w += p.dt } }
            return w > 0 ? s / w : nil
        }
        return Tiles(level: last.th.level, pGHz: avg(\.pGHz), pCap: r.compactMap(\.th.pCap).max(),
                     eGHz: avg(\.eGHz), eCap: r.compactMap(\.th.eCap).max(), tSkin: avg(\.tSkin))
    }
}
