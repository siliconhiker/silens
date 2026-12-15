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
        /// 块的名字分中英；App 的名字两份一样
        public var name: LocalizedText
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
    /// 在 t0 之后找整机功率的台阶：按分钟求平均（按各行的时长加权），比较每个分钟边界前后各 4 分钟的平均，
    /// 涨跌够大（至少 0.8 W，且至少是之前的 15%）而且是前后 5 分钟里变化最大的那个，才算一次跳变。
    /// 用分钟平均是为了不被几秒钟的毛刺骗到；要求“5 分钟里最大”是因为一个台阶会让相邻几个分钟边界都超过阈值。
    /// 一行跨了分钟边界时按它的结束时刻归到某一分钟；行长 30 秒，误差在半分钟以内
    public static func jumps(_ rows: [PowerRow], since t0: Double = 0, limit: Int = 6) -> [Jump] {
        var mins: [Double: (sum: Double, w: Double)] = [:]
        for r in rows where r.ts >= t0 {
            let m = (r.ts / 60).rounded(.down) * 60
            mins[m, default: (0, 0)].sum += r.total * r.dt
            mins[m, default: (0, 0)].w += r.dt
        }
        func avg(_ ms: [Double]) -> Double? {
            let xs = ms.compactMap { mins[$0] }
            let w = xs.reduce(0) { $0 + $1.w }
            return xs.count >= 3 && w > 0 ? xs.reduce(0) { $0 + $1.sum } / w : nil
        }
        var cand: [Jump] = []
        for m in mins.keys.sorted() {
            guard let before = avg((1...4).map { m - 60 * Double($0) }), let after = avg((0...3).map { m + 60 * Double($0) }) else { continue }
            let j = Jump(t: m, before: before, after: after)
            if abs(j.delta) >= 0.8, abs(j.delta) >= 0.15 * j.before { cand.append(j) }
        }
        let peaks = cand.filter { e in !cand.contains { $0 != e && abs($0.t - e.t) <= 300 && abs($0.delta) > abs(e.delta) } }
        return Array(peaks.suffix(limit))
    }

    /// 基线段和对比段各自的平均（都按时长加权）：各块功率、各 App 分到的功率
    public static func compare(base: ClosedRange<Double>, after: ClosedRange<Double>, rows: [PowerRow], parts: [Part]) -> Comparison {
        func mean(_ r: ClosedRange<Double>, _ f: (PowerRow) -> Double) -> Double? { rows.weightedMean(r.lowerBound, r.upperBound, f) }
        var items = parts.enumerated().map { i, p in
            Comparison.Item(id: p.id, name: p.name, base: mean(base) { $0.parts()[i] } ?? 0, after: mean(after) { $0.parts()[i] } ?? 0)
        }
        items.sort { abs($0.delta) > abs($1.delta) }
        let tb = mean(base, \.total), ta = mean(after, \.total)
        func brightMean(_ r: ClosedRange<Double>) -> Double? {
            var s = 0.0, w = 0.0
            for x in rows where x.ts > r.lowerBound && x.ts <= r.upperBound { if let b = x.bright { s += b * x.dt; w += x.dt } }
            return w > 0 ? s / w : nil
        }
        return Comparison(
            base: base, after: after,
            total: tb.flatMap { b in ta.map { (b, $0) } },
            parts: items, bright: (brightMean(base), brightMean(after)), usb: (mean(base, \.usb) ?? 0, mean(after, \.usb) ?? 0),
            cpu: table(rows, base, after, \.cpuW), gpu: table(rows, base, after, \.gpuW))
    }

    /// 各 App 在两段里分到的平均功率（W），按变化从大到小
    private static func table(_ rows: [PowerRow], _ base: ClosedRange<Double>, _ after: ClosedRange<Double>, _ f: KeyPath<AppRecord, Double>) -> Comparison.ProcTable {
        func means(_ r: ClosedRange<Double>) -> ([String: Double], [String: String], Int) {
            var tot: [String: Double] = [:], names: [String: String] = [:], w = 0.0, n = 0
            for row in rows where row.ts > r.lowerBound && row.ts <= r.upperBound {
                w += row.dt; n += 1
                for a in row.apps { tot[a.key, default: 0] += a[keyPath: f] * row.dt; names[a.key] = a.name }
            }
            return (w > 0 ? tot.mapValues { $0 / w } : [:], names, n)
        }
        let (mb, nb1, nb) = means(base), (ma, na1, na) = means(after)
        let names = nb1.merging(na1) { a, _ in a }
        var items = Set(mb.keys).union(ma.keys).map { Comparison.Item(id: $0, name: .or(names[$0] ?? $0, nil), base: mb[$0] ?? 0, after: ma[$0] ?? 0) }
        items = items.filter { max($0.base, $0.after) >= 0.02 }
        items.sort { abs($0.delta) != abs($1.delta) ? abs($0.delta) > abs($1.delta) : $0.name.zh < $1.name.zh }
        return .init(items: Array(items.prefix(12)), n: (nb, na))
    }

    /// 一句话的结论：涨了多少，主要来自哪几块，同一段时间哪些 App 分到的功率变化最大
    public static func explain(_ c: Comparison) -> LocalizedText {
        guard let tot = c.total else {
            return L("这两段里有一段没有功耗读数（机器在睡眠，或者 App 刚启动）。", "One of the two spans has no power readings (the Mac was asleep, or the app had just started).")
        }
        func signed(_ v: Double) -> String { (v > 0 ? "+" : v < 0 ? "−" : "") + String(format: "%.2f", abs(v)) }
        func list(_ xs: [Comparison.Item], paren: Bool) -> LocalizedText {
            let f: (Comparison.Item, Bool) -> String = { x, en in
                let n = x.name.pick(english: en)
                return paren ? (en ? "\(n) (\(signed(x.delta)) W)" : "\(n)（\(signed(x.delta)) W）") : "\(n) \(signed(x.delta)) W"
            }
            return L(xs.map { f($0, false) }.joined(separator: "、"), xs.map { f($0, true) }.joined(separator: ", "))
        }
        let dt = tot.after - tot.base, sg: Double = dt < 0 ? -1 : 1
        var s = L(String(format: "整机从 %.2f W %@ %.2f W（%@ W）。", tot.base, dt >= 0 ? "升到" : "降到", tot.after, signed(dt)),
                  String(format: "The Mac went from %.2f W %@ %.2f W (%@ W). ", tot.base, dt >= 0 ? "up to" : "down to", tot.after, signed(dt)))
        let top = Array(c.parts.filter { $0.delta * sg >= 0.1 }.prefix(3))
        if !top.isEmpty { s = s + L("主要来自 ", "Mostly from ") + list(top, paren: false) + L("。", ". ") }
        let gpuTop = c.gpu.comparable ? Array(c.gpu.items.filter { $0.delta * sg >= 0.1 }.prefix(2)) : []
        let cpuTop = c.cpu.comparable ? Array(c.cpu.items.filter { $0.delta * sg >= 0.1 }.prefix(3)) : []
        if !gpuTop.isEmpty { s = s + L("GPU 上变化最多的是 ", "Biggest changes on the GPU: ") + list(gpuTop, paren: true) + L("。", ". ") }
        if !cpuTop.isEmpty { s = s + L("CPU 上变化最多的是 ", "Biggest changes on the CPU: ") + list(cpuTop, paren: true) + L("。", ". ") }
        if let b0 = c.bright.base, let b1 = c.bright.after, abs(b1 - b0) >= 0.03 {
            s = s + L(String(format: "亮度从 %.0f%% 变到 %.0f%%，“其他”里的屏幕功率会跟着变。", b0 * 100, b1 * 100),
                      String(format: "Brightness went from %.0f%% to %.0f%%, so the screen power inside \"Other\" changes with it. ", b0 * 100, b1 * 100))
        }
        if c.usb.after - c.usb.base >= 0.3 { s = s + L("USB-C 口上接了设备在取电。", "A device is drawing power from a USB-C port. ") }
        if top.isEmpty && gpuTop.isEmpty && cpuTop.isEmpty { s = s + L("没有哪一块或哪个 App 单独变化明显。", "No single part or app changed noticeably on its own.") }
        return LocalizedText(s.zh, s.en.trimmingCharacters(in: .whitespaces))
    }
}
