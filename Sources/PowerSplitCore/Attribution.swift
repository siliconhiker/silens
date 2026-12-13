import Foundation

/// 整机功率的一次台阶
public struct Jump: Sendable, Identifiable, Equatable {
    public var t: Double
    public var before: Double
    public var after: Double
    public var id: Double { t }
    public var delta: Double { after - before }
}

public struct Comparison: Sendable {
    public struct Item: Sendable, Identifiable {
        public var id: String
        public var name: String
        public var base: Double
        public var after: Double
        public var delta: Double { after - base }
    }
    public struct ProcTable: Sendable {
        /// 按变化从大到小，最多 12 项
        public var items: [Item]
        /// 两段里各有多少条逐进程记录。有一段是 0 时不能拿 0 去比
        public var n: (base: Int, after: Int)
        public var comparable: Bool { n.base > 0 && n.after > 0 }
    }
    public var base: ClosedRange<Double>
    public var after: ClosedRange<Double>
    /// 两段的整机平均。有一段没有读数（机器在睡眠）时是 nil
    public var total: (base: Double, after: Double)?
    /// 各块，按变化从大到小
    public var parts: [Item]
    public var bright: (base: Double?, after: Double?)
    public var usb: (base: Double, after: Double)
    public var cpu: ProcTable
    public var gpu: ProcTable
}

public enum Attribution {
    /// 在 t0 之后找整机功率的台阶：按分钟求平均，比较每个分钟边界前后各 4 分钟的平均，
    /// 涨跌够大（至少 0.8 W，且至少是之前的 15%）而且是前后 5 分钟里变化最大的那个，才算一次跳变。
    /// 用分钟平均是为了不被几秒钟的毛刺骗到；要求“5 分钟里最大”是因为一个台阶会让相邻几个分钟边界都超过阈值
    public static func jumps(_ rows: [PowerRow], since t0: Double = 0, limit: Int = 6) -> [Jump] {
        var mins: [Double: (sum: Double, n: Int)] = [:]
        for r in rows where r.ts >= t0 {
            let m = (r.ts / 60).rounded(.down) * 60
            mins[m, default: (0, 0)].sum += r.total
            mins[m, default: (0, 0)].n += 1
        }
        func avg(_ m: Double) -> Double? { mins[m].map { $0.sum / Double($0.n) } }
        var cand: [Jump] = []
        for m in mins.keys.sorted() {
            let pre = (1...4).compactMap { avg(m - 60 * Double($0)) }, post = (0...3).compactMap { avg(m + 60 * Double($0)) }
            guard pre.count >= 3, post.count >= 3 else { continue }
            let j = Jump(t: m, before: pre.reduce(0, +) / Double(pre.count), after: post.reduce(0, +) / Double(post.count))
            if abs(j.delta) >= 0.8, abs(j.delta) >= 0.15 * j.before { cand.append(j) }
        }
        let peaks = cand.filter { e in !cand.contains { $0 != e && abs($0.t - e.t) <= 300 && abs($0.delta) > abs(e.delta) } }
        return Array(peaks.suffix(limit))
    }

    /// 基线段和对比段各自的平均：各块功率、各 App 的 CPU、各进程的 GPU 时间
    public static func compare(base: ClosedRange<Double>, after: ClosedRange<Double>, power: [PowerRow], cpu: [ProcRow], gpu: [ProcRow], parts: [Part]) -> Comparison {
        let pb = power.filter { inside($0.ts, base) }, pa = power.filter { inside($0.ts, after) }
        func mean(_ rows: [PowerRow], _ f: (PowerRow) -> Double) -> Double { rows.isEmpty ? 0 : rows.reduce(0) { $0 + f($1) } / Double(rows.count) }
        func meanBright(_ rows: [PowerRow]) -> Double? {
            let v = rows.compactMap(\.bright)
            return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
        }
        var items = parts.enumerated().map { i, p in
            Comparison.Item(id: p.id, name: p.name, base: mean(pb) { $0.parts()[i] }, after: mean(pa) { $0.parts()[i] })
        }
        items.sort { abs($0.delta) > abs($1.delta) }
        return Comparison(
            base: base, after: after,
            total: pb.isEmpty || pa.isEmpty ? nil : (mean(pb, \.total), mean(pa, \.total)),
            parts: items, bright: (meanBright(pb), meanBright(pa)), usb: (mean(pb, \.usb), mean(pa, \.usb)),
            cpu: table(cpu, base, after), gpu: table(gpu, base, after))
    }

    /// 两段是左闭右开的：正好落在分界时刻的那一行只算进后一段
    private static func inside(_ t: Double, _ r: ClosedRange<Double>) -> Bool { r.lowerBound <= t && t < r.upperBound }

    private static func table(_ hist: [ProcRow], _ base: ClosedRange<Double>, _ after: ClosedRange<Double>) -> Comparison.ProcTable {
        func means(_ r: ClosedRange<Double>) -> ([String: Double], Int) {
            let rows = hist.filter { inside($0.ts, r) }
            var tot: [String: Double] = [:]
            for row in rows { for (k, v) in row.use { tot[k, default: 0] += v } }
            return (tot.mapValues { $0 / Double(max(1, rows.count)) }, rows.count)
        }
        let (mb, nb) = means(base), (ma, na) = means(after)
        var items = Set(mb.keys).union(ma.keys).map { Comparison.Item(id: $0, name: $0, base: mb[$0] ?? 0, after: ma[$0] ?? 0) }
        items.sort { abs($0.delta) != abs($1.delta) ? abs($0.delta) > abs($1.delta) : $0.name < $1.name }
        return .init(items: Array(items.prefix(12)), n: (nb, na))
    }

    /// 一句话的结论：涨了多少，主要来自哪几块，同一段时间哪些进程的 GPU / CPU 变化最大
    public static func explain(_ c: Comparison) -> String {
        guard let tot = c.total else { return "这两段里有一段没有功耗读数（机器在睡眠，或者 App 刚启动）。" }
        func signed(_ v: Double) -> String { (v > 0 ? "+" : v < 0 ? "−" : "") + String(format: "%.2f", abs(v)) }
        func pct(_ v: Double) -> String { String(format: "%.0f%%", v) }
        let dt = tot.after - tot.base, sg: Double = dt < 0 ? -1 : 1
        var s = String(format: "整机从 %.2f W %@ %.2f W（%@ W）。", tot.base, dt >= 0 ? "升到" : "降到", tot.after, signed(dt))
        let top = c.parts.filter { $0.delta * sg >= 0.1 }.prefix(3)
        if !top.isEmpty { s += "主要来自 " + top.map { "\($0.name) \(signed($0.delta)) W" }.joined(separator: "、") + "。" }
        let gpuTop = c.gpu.comparable ? Array(c.gpu.items.filter { $0.delta * sg >= 2 }.prefix(2)) : []
        let cpuTop = c.cpu.comparable ? Array(c.cpu.items.filter { $0.delta * sg >= 3 }.prefix(3)) : []
        if !gpuTop.isEmpty { s += "同一段时间 GPU 时间变化最多的是 " + gpuTop.map { "\($0.name)（\(pct($0.base)) → \(pct($0.after))）" }.joined(separator: "、") + "。" }
        if !cpuTop.isEmpty { s += "CPU 变化最多的是 " + cpuTop.map { "\($0.name)（\(pct($0.base)) → \(pct($0.after))）" }.joined(separator: "、") + "。" }
        if let b0 = c.bright.base, let b1 = c.bright.after, abs(b1 - b0) >= 0.03 {
            s += "亮度从 \(pct(b0 * 100)) 变到 \(pct(b1 * 100))，“其他”里的屏幕功率会跟着变。"
        }
        if c.usb.after - c.usb.base >= 0.3 { s += "USB-C 口上接了设备在取电。" }
        if top.isEmpty && gpuTop.isEmpty && cpuTop.isEmpty { s += "没有哪一块或哪个进程单独变化明显。" }
        return s
    }
}
