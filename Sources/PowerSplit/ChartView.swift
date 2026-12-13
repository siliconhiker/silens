import Charts
import PowerSplitCore
import SwiftUI

/// 各块功率随时间的堆叠图。按住鼠标拖出一段，松开后和它前面同样长的一段比
struct ChartView: View {
    @EnvironmentObject var engine: Engine
    @State private var dragStart: Double?
    @State private var dragNow: Double?
    @State private var hover: Double?

    struct Point: Identifiable {
        var id: String { "\(part)\(ts)" }
        var ts: Double
        var part: String
        var watts: Double
    }

    struct Bucket { var ts: Double; var total: Double; var parts: [Double] }

    /// 把时间窗切成最多 300 格，每格取平均：6 小时有 4000 多个点，逐点画既慢又看不清。
    /// 没有数据的格子（机器在睡眠）画成 0，不让曲线从睡前直接连到醒后
    private var buckets: [Bucket] {
        let rows = engine.rows, interval = engine.recorder?.interval ?? 5
        guard let last = rows.last, let first = rows.first else { return [] }
        let t1 = last.ts, t0 = max(t1 - engine.window, min(t1 - 300, first.ts - interval))
        let n = min(300, max(1, Int(((t1 - t0) / (interval * 1.5)).rounded()))), w = (t1 - t0) / Double(n)
        var sum = [[Double]](repeating: [Double](repeating: 0, count: engine.parts.count + 1), count: n), cnt = [Int](repeating: 0, count: n)
        for r in rows where r.ts > t0 {
            let i = min(n - 1, Int((r.ts - t0) / w))
            cnt[i] += 1
            sum[i][0] += r.total
            for (k, v) in r.parts().enumerated() { sum[i][k + 1] += max(0, v) }
        }
        return (0..<n).map { i in
            let c = Double(max(1, cnt[i]))
            return Bucket(ts: t0 + (Double(i) + 0.5) * w, total: sum[i][0] / c, parts: sum[i].dropFirst().map { $0 / c })
        }
    }

    var body: some View {
        let data = buckets, names = engine.parts.map(\.name)
        let points = data.flatMap { b in engine.parts.enumerated().map { Point(ts: b.ts, part: $1.name, watts: b.parts[$0]) } }
        VStack(alignment: .leading, spacing: 4) {
            Chart {
                ForEach(points) { p in
                    AreaMark(x: .value("时间", Date(timeIntervalSince1970: p.ts)), y: .value("功率", p.watts))
                        .foregroundStyle(by: .value("块", p.part))
                        .interpolationMethod(.stepCenter)
                }
                if let c = engine.comparison {
                    band(c.base, .gray)
                    band(c.after, .accentColor)
                }
                if let a = dragStart, let b = dragNow { band(min(a, b)...max(a, b), .accentColor) }
                if let hover {
                    RuleMark(x: .value("时间", Date(timeIntervalSince1970: hover))).foregroundStyle(.secondary).lineStyle(.init(lineWidth: 1))
                }
            }
            .chartForegroundStyleScale(domain: names, range: engine.parts.map { Palette.color($0.id, in: engine.parts) })
            .chartYAxisLabel("W")
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 8)) { AxisGridLine(); AxisValueLabel(format: .dateTime.hour().minute()) } }
            .chartLegend(position: .bottom, alignment: .leading)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    let time: (CGFloat) -> Double? = { x in
                        guard let frame = proxy.plotFrame else { return nil }
                        let origin = geo[frame].origin.x
                        return (proxy.value(atX: min(max(x - origin, 0), geo[frame].width)) as Date?)?.timeIntervalSince1970
                    }
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let p) = phase { hover = time(p.x) } else { hover = nil }
                        }
                        .gesture(DragGesture(minimumDistance: 3)
                            .onChanged { g in
                                if dragStart == nil { dragStart = time(g.startLocation.x) }
                                dragNow = time(g.location.x)
                            }
                            .onEnded { _ in
                                defer { dragStart = nil; dragNow = nil }
                                guard let a = dragStart, let b = dragNow else { return }
                                let a0 = min(a, b), a1 = max(a, b)
                                guard a1 - a0 >= 60 else { return }      // 短于 1 分钟的当作误触
                                engine.compare(base: (a0 - (a1 - a0))...a0, after: a0...a1)
                            })
                }
            }
            .frame(height: 260)
            Text(readout(data)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func band(_ r: ClosedRange<Double>, _ color: Color) -> some ChartContent {
        RectangleMark(xStart: .value("", Date(timeIntervalSince1970: r.lowerBound)), xEnd: .value("", Date(timeIntervalSince1970: r.upperBound)))
            .foregroundStyle(color.opacity(0.18))
    }

    private func readout(_ data: [Bucket]) -> String {
        guard let hover, let b = data.min(by: { abs($0.ts - hover) < abs($1.ts - hover) }) else {
            return "鼠标移到图上看某一时刻的数；按住拖出一段，和它前面同样长的一段比"
        }
        let parts = zip(engine.parts, b.parts).filter { $0.1 >= 0.05 }.map { String(format: "%@ %.2f", $0.0.name, $0.1) }
        return String(format: "%@  整机 %.2f W  ·  ", hm(b.ts), b.total) + parts.joined(separator: "  ·  ")
    }
}
