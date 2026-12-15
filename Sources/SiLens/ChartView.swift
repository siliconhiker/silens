import Charts
import SiLensCore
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

    var body: some View {
        let data = engine.chart, names = engine.parts.map(\.name.text)
        let points = data.flatMap { b in engine.parts.enumerated().map { Point(ts: b.ts, part: $1.name.text, watts: b.parts[$0]) } }
        VStack(alignment: .leading, spacing: 4) {
            Chart {
                ForEach(points) { p in
                    AreaMark(x: .value(T("时间", "Time"), Date(timeIntervalSince1970: p.ts)), y: .value(T("功率", "Power"), p.watts))
                        .foregroundStyle(by: .value(T("块", "Part"), p.part))
                        .interpolationMethod(.stepCenter)
                }
                if let c = engine.comparison {
                    band(c.base, .gray)
                    band(c.after, .accentColor)
                }
                if let a = dragStart, let b = dragNow { band(min(a, b)...max(a, b), .accentColor) }
                if let hover {
                    RuleMark(x: .value(T("时间", "Time"), Date(timeIntervalSince1970: hover))).foregroundStyle(.secondary).lineStyle(.init(lineWidth: 1))
                }
            }
            .chartForegroundStyleScale(domain: names, range: engine.parts.map { Palette.color($0.id, in: engine.parts) })
            .chartYAxisLabel("W")
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { AxisGridLine(); AxisValueLabel(format: .dateTime.hour().minute()) } }
            // 和散热曲线同一个时间范围（整个时间窗，没数据的地方留空），两张图上下对得齐
            .chartXScale(domain: Date(timeIntervalSince1970: engine.thermalRange.lowerBound)...Date(timeIntervalSince1970: engine.thermalRange.upperBound))
            // Charts 自带的图例一行放不下时不折行，英文时会被截掉；自己画一个能折行的
            .chartLegend(.hidden)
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
            FlowLayout(spacing: 12, lineSpacing: 4) {
                ForEach(engine.parts, id: \.id) { p in
                    HStack(spacing: 4) {
                        Circle().fill(Palette.color(p.id, in: engine.parts)).frame(width: 8, height: 8)
                        Text(p.name.text).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            Text(readout(data)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func band(_ r: ClosedRange<Double>, _ color: Color) -> some ChartContent {
        RectangleMark(xStart: .value("", Date(timeIntervalSince1970: r.lowerBound)), xEnd: .value("", Date(timeIntervalSince1970: r.upperBound)))
            .foregroundStyle(color.opacity(0.18))
    }

    private func readout(_ data: [ChartBucket]) -> String {
        guard let hover, let b = data.min(by: { abs($0.ts - hover) < abs($1.ts - hover) }) else {
            return T("鼠标移到图上看某一时刻的数；按住拖出一段，和它前面同样长的一段比", "Hover over the chart to read a moment; drag out a span to compare it with the same length before it")
        }
        let parts = zip(engine.parts, b.parts).filter { $0.1 >= 0.05 }.map { String(format: "%@ %.2f", $0.0.name.text, $0.1) }
        return String(format: T("%@  整机 %.2f W  ·  ", "%@  Total %.2f W  ·  "), hm(b.ts), b.total) + parts.joined(separator: "  ·  ")
    }
}
