import Charts
import SiLensCore
import SwiftUI

/// 第二页的“散热与降频”：四张卡片、限速提示、频率和温度曲线、各等级下的表现、等级变化记录。
/// 和看板 index.html 的 #thermal 一一对应
struct ThermalSection: View {
    @EnvironmentObject var engine: Engine
    @AppStorage("thermalCurves") private var curves = true
    @AppStorage("thermalMore") private var more = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(T("散热与降频", "Heat & throttling")).font(.title3.weight(.semibold))
            if let c = engine.recorder.clamp { ClampBanner(c: c) }
            ThermalTiles()
            DisclosureGroup(isExpanded: $curves) {
                ThermalChart().padding(.top, 6)
            } label: {
                Text(T("频率和温度曲线", "Clock and temperature charts")).foregroundStyle(.secondary)
            }
            DisclosureGroup(isExpanded: $more) {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 24) { LevelTable(); EventList() }
                        VStack(alignment: .leading, spacing: 12) { LevelTable(); EventList() }
                    }
                    Text(T("上面几张卡片和功耗分解一样取最近 30 秒：频率、温度是平均值，“用到的最高档”是这段里的最大值，热压力等级是当前值。主信号是系统的热压力等级，也就是 powermetrics 里 Current pressure level 的来源，离开 Nominal 就表示系统开始因为发热限制性能，图上用底色标出。频率来自各簇在每个调频档位上的停留时间，只统计簇里有核在跑的时刻；平均频率下降可能只是没活干，所以左边的表只统计 P 簇基本占满（平均至少四分之三的核在跑）的时刻。图上的空白是机器在睡眠。功率没有画成曲线，鼠标移到图上的浮窗里有：整机功率是 SMC 的 PSTR，P 核、E 核功率是两簇电源轨的实测。温度是 SMC 传感器按键名分组后取最大值，苹果没有公开这些键的含义，TVS0/1 是按实测行为推断的机身表面估算值。全部不需要管理员权限。",
                           "Like the power breakdown, the tiles above use the last 30 seconds: clocks and temperatures are averages, “highest step used” is the maximum in that span, and thermal pressure is the current value. The main signal is macOS's thermal pressure level, the same source as “Current pressure level” in powermetrics; anything above Nominal means the system has started limiting performance because of heat, shaded on the chart. Clocks come from how long each cluster spends at each frequency step, counted only while a core in the cluster is running. A lower average clock may just mean there's little work, so the table on the left only counts moments when the P cluster is nearly full (at least three quarters of its cores busy on average). Gaps in the chart are sleep. Power isn't drawn as a line; hover the chart to see it: total power is the SMC's PSTR, and P-core and E-core power are the measured rails of the two clusters. Temperatures are SMC sensors grouped by key name, taking the maximum; Apple doesn't document these keys, and TVS0/1 looks like a case surface estimate based on how it behaves. None of this needs admin rights."))
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
            } label: {
                Text(T("各等级下的频率、等级变化记录和数据来源", "Clocks at each pressure level, level history and data sources")).foregroundStyle(.secondary)
            }
        }
    }
}

/// 等级名，带等级颜色的小标签
struct LevelChip: View {
    let level: Int?

    var body: some View {
        let name = level.map { Thermal.levels.indices.contains($0) ? Thermal.levels[$0] : "?" } ?? T("未知", "unknown")
        Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(level.map(Theme.thermal) ?? Theme.idle))
    }
}

/// “整机性能被限制”：P 簇整簇不用、E 簇停在最低档（Thermal.clamp）
struct ClampBanner: View {
    let c: Thermal.ClampState

    var body: some View {
        let since = Date(timeIntervalSince1970: c.since).formatted(date: .omitted, time: .shortened)
        let e = String(format: "%.1f", c.eCores), g = String(format: "%.2f", c.eGHz)
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.bad)
            (Text(T("整机性能被限制：", "The whole Mac is being held back: ")).bold()
             + Text(T("至少从 \(since) 起，P 簇整簇没有被使用，E 簇平均有 \(e) 个核在跑却一直停在最低档 \(g) GHz。正常情况下有活干时 P 核会被唤醒、E 核也会升频。所以各 App 的“排队”都偏高、等效 GHz 都是 \(g)，这是系统层面的限速，不是某个 App 的问题。SiLens 读不到系统这样做的原因，常见的有低电量模式、电池供电能力不足、第三方电源管理工具。",
                      "since at least \(since), the P cores haven't been used at all, and the E cores (\(e) busy on average) are stuck at their lowest clock, \(g) GHz. Normally P cores wake up and E cores speed up when there's work. That's why every app shows high “Wait” and the same \(g) GHz: it's a system-wide limit, not a problem with any one app. SiLens can't see why macOS is doing this; common causes are Low Power Mode, a battery that can't deliver enough power, or a third-party power management tool.")))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bad.opacity(0.1)))
    }
}

struct ThermalTiles: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let t = ThermalSeries.tiles(engine.points)
        let dv = DVFS.current
        let pMax = dv.pMHz?.last.map { $0 / 1000 }, eMax = dv.eMHz?.last.map { $0 / 1000 }
        let since: String? = engine.thermalSince.flatMap { s in engine.points.last.map { Overview.span($0.ts - s).text } }
        HStack(spacing: 10) {
            tile(AnyView(LevelChip(level: t?.level).scaleEffect(1.25, anchor: .leading)),
                 T("热压力等级", "Thermal pressure") + (since.map { T("，已持续 ", ", for ") + $0 } ?? ""))
            tile(ghz(t?.pGHz, t?.pCap), T("P 簇频率 GHz：平均 / 用到的最高档（硬件上限 \(f(pMax, 2))）", "P-cluster clock GHz: average / highest step used (hardware max \(f(pMax, 2)))"))
            tile(ghz(t?.eGHz, t?.eCap), T("E 簇频率 GHz（硬件上限 \(f(eMax, 2))）", "E-cluster clock GHz (hardware max \(f(eMax, 2)))"))
            tile(AnyView(Text(f(t?.tSkin, 1) + " ℃").font(.title2.weight(.semibold)).monospacedDigit()), T("TVS0/1（机身表面估算）", "TVS0/1 (case surface estimate)"))
        }
        // 四张一样高：文字折行多的那张决定高度
        .fixedSize(horizontal: false, vertical: true)
    }

    private func ghz(_ avg: Double?, _ cap: Double?) -> AnyView {
        AnyView(HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(f(avg, 2)).font(.title2.weight(.semibold))
            Text("/ " + f(cap, 2)).font(.callout).foregroundStyle(.secondary)
        }.monospacedDigit())
    }

    private func tile(_ value: AnyView, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            value.frame(height: 28, alignment: .leading)
            Text(label).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 78, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }
}

/// 两张小图：频率（P、E 簇平均），温度（各组最高）。顶上一条等级色带，离开 Nominal 的时段铺底色；没有数据的格子断开
struct ThermalChart: View {
    @EnvironmentObject var engine: Engine
    @State private var hover: Double?

    struct Line { let key: ThermalSeries.Key; let name: String; let color: Color; var dashed = false }

    var body: some View {
        let freq = [Line(key: .pGHz, name: T("P 簇平均", "P cluster avg"), color: Theme.pCore),
                    Line(key: .eGHz, name: T("E 簇平均", "E cluster avg"), color: Theme.eCore)]
        let temp = [Line(key: .tP, name: T("P 核最高", "P core max"), color: Theme.pCore),
                    Line(key: .tE, name: T("E 核最高", "E core max"), color: Theme.eCore),
                    Line(key: .tGpu, name: "GPU", color: Theme.gpu),
                    Line(key: .tAne, name: "ANE", color: Theme.ane),
                    Line(key: .tSkin, name: T("TVS0/1（机身表面估算）", "TVS0/1 (case surface est.)"), color: Theme.gpu, dashed: true),
                    Line(key: .tBatt, name: T("电池", "Battery"), color: Theme.idle)]
        let pMax = DVFS.current.pMHz?.last.map { ($0 / 1000).rounded(.up) } ?? 5
        VStack(alignment: .leading, spacing: 10) {
            panel(T("频率 GHz", "Clock GHz"), freq, yDomain: 0...pMax, band: true)
            panel(T("温度 ℃", "Temp ℃"), temp, yDomain: nil, band: false)
            if let h = hover, let b = nearest(h) { HoverReadout(b: b) }
            else { Text(T("鼠标移到图上看某一时刻的读数", "Hover the chart to see the readings at that moment")).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private struct Seg: Identifiable { let id: String; let ts: Double; let y: Double; let line: Int; let seg: Int }

    @ViewBuilder
    private func panel(_ title: String, _ lines: [Line], yDomain: ClosedRange<Double>?, band: Bool) -> some View {
        let bs = engine.thermalBuckets
        // 每条线按空格子断成几段，段号进 series，Charts 就不会把睡眠两边连成一条斜线
        let pts: [Seg] = lines.enumerated().flatMap { li, l in
            var seg = 0, prevNil = true, out: [Seg] = []
            for (i, b) in bs.enumerated() {
                guard let b, let y = b.v[l.key] else { if !prevNil { seg += 1 }; prevNil = true; continue }
                prevNil = false
                out.append(Seg(id: "\(li)-\(i)", ts: b.ts, y: y, line: li, seg: seg))
            }
            return out
        }
        let lo = yDomain?.lowerBound ?? 20
        let hi = yDomain?.upperBound ?? max(40, ((pts.map(\.y).max() ?? 40) / 10).rounded(.up) * 10)
        let r = engine.thermalRange, w = (r.upperBound - r.lowerBound) / Double(max(1, bs.count))
        let runs = levelRuns(bs, from: r.lowerBound, width: w)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(title).font(.caption.weight(.semibold))
                ForEach(lines.indices, id: \.self) { i in
                    HStack(spacing: 3) {
                        Rectangle().fill(lines[i].color).frame(width: 12, height: 2).opacity(lines[i].dashed ? 0.6 : 1)
                        Text(lines[i].name).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Chart {
                // 等级：相邻同等级的格子并成一段（一格一个矩形会在接缝处叠出竖条纹）；离开 Nominal 的段铺底色，频率图顶上再画一条色带
                ForEach(runs.indices, id: \.self) { i in
                    let run = runs[i]
                    if run.level > 0 {
                        RectangleMark(xStart: .value("t", date(run.t0)), xEnd: .value("t", date(run.t1)), yStart: .value("y", lo), yEnd: .value("y", hi))
                            .foregroundStyle(Theme.thermal(run.level).opacity(run.level > 1 ? 0.2 : 0.13))
                    }
                    if band {
                        RectangleMark(xStart: .value("t", date(run.t0)), xEnd: .value("t", date(run.t1)),
                                      yStart: .value("y", hi - (hi - lo) * 0.06), yEnd: .value("y", hi))
                            .foregroundStyle(Theme.thermal(run.level))
                    }
                }
                ForEach(pts) { p in
                    LineMark(x: .value("t", date(p.ts)), y: .value("y", min(hi, p.y)), series: .value("s", "\(p.line)-\(p.seg)"))
                        .foregroundStyle(lines[p.line].color)
                        .lineStyle(StrokeStyle(lineWidth: lines[p.line].dashed ? 1.1 : 1.6, dash: lines[p.line].dashed ? [4, 3] : []))
                }
                if let hover { RuleMark(x: .value("t", date(hover))).foregroundStyle(.secondary).lineStyle(.init(lineWidth: 1)) }
            }
            .chartXScale(domain: date(r.lowerBound)...date(r.upperBound))
            .chartYScale(domain: lo...hi)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) { AxisGridLine(); AxisValueLabel(format: .dateTime.hour().minute()) } }
            .chartLegend(.hidden)
            .frame(height: 110)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let pt):
                                guard let frame = proxy.plotFrame else { return }
                                let x = pt.x - geo[frame].origin.x
                                hover = (proxy.value(atX: x, as: Date.self)).map(\.timeIntervalSince1970)
                            case .ended: hover = nil
                            }
                        }
                }
            }
        }
    }

    private func date(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }

    private struct Run { let level: Int; let t0: Double; let t1: Double }

    private func levelRuns(_ bs: [ThermalSeries.Bucket?], from t0: Double, width w: Double) -> [Run] {
        var out: [Run] = [], i = 0
        while i < bs.count {
            let l = bs[i]?.level
            var j = i + 1
            while j < bs.count, bs[j]?.level == l { j += 1 }
            if let l { out.append(Run(level: l, t0: t0 + Double(i) * w, t1: t0 + Double(j) * w)) }
            i = j
        }
        return out
    }

    /// 落在空格子上就取最近的一个（左右各找 6 格）
    private func nearest(_ t: Double) -> ThermalSeries.Bucket? {
        let bs = engine.thermalBuckets, r = engine.thermalRange
        guard !bs.isEmpty else { return nil }
        let i = Int((t - r.lowerBound) / (r.upperBound - r.lowerBound) * Double(bs.count))
        for d in 0..<6 {
            for j in [i + d, i - d] where bs.indices.contains(j) { if let b = bs[j] { return b } }
        }
        return nil
    }
}

/// 图下的读数（看板是悬停浮窗）
struct HoverReadout: View {
    let b: ThermalSeries.Bucket

    var body: some View {
        let v = b.v
        let fx = { (k: ThermalSeries.Key, d: Int) in f(v[k], d) }
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(Date(timeIntervalSince1970: b.ts).formatted(date: .omitted, time: .shortened)).bold().monospacedDigit()
                if b.level != nil { LevelChip(level: b.level) }
            }
            Text(T("P 簇 \(fx(.pGHz, 2)) GHz，最高档 \(fx(.pCap, 2))，平均 \(fx(.pCores, 1)) 个核在跑", "P cluster \(fx(.pGHz, 2)) GHz, top step \(fx(.pCap, 2)), \(fx(.pCores, 1)) cores busy on average"))
            Text(T("E 簇 \(fx(.eGHz, 2)) GHz，最高档 \(fx(.eCap, 2))，平均 \(fx(.eCores, 1)) 个核在跑", "E cluster \(fx(.eGHz, 2)) GHz, top step \(fx(.eCap, 2)), \(fx(.eCores, 1)) cores busy on average"))
            Text(T("功率：整机 \(fx(.total, 1)) W · P 核 \(fx(.cpuP, 2)) · E 核 \(fx(.cpuE, 2))", "Power: total \(fx(.total, 1)) W · P \(fx(.cpuP, 2)) · E \(fx(.cpuE, 2))"))
            Text(T("温度：P 核 \(fx(.tP, 0)) · E 核 \(fx(.tE, 0)) · GPU \(fx(.tGpu, 0)) · ANE \(fx(.tAne, 0)) · TVS \(fx(.tSkin, 1)) · 掌托 \(fx(.tPalm, 1)) · 电池 \(fx(.tBatt, 1)) ℃",
                   "Temp: P \(fx(.tP, 0)) · E \(fx(.tE, 0)) · GPU \(fx(.tGpu, 0)) · ANE \(fx(.tAne, 0)) · TVS \(fx(.tSkin, 1)) · palm rest \(fx(.tPalm, 1)) · battery \(fx(.tBatt, 1)) ℃"))
        }
        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
    }
}

/// 各热压力等级下的表现：时间占比、P 簇占满时的平均频率和用到的最高档、整机平均功率
struct LevelTable: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let rows = engine.levelStats
        let tot = max(1e-9, rows.reduce(0) { $0 + $1.seconds })
        VStack(alignment: .leading, spacing: 6) {
            Text(T("各热压力等级下的表现", "Performance at each thermal pressure level")).font(.subheadline.weight(.semibold))
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow {
                    Text(T("等级", "Level")).gridColumnAlignment(.leading)
                    Text(T("时间占比", "Share of time"))
                    Text(T("P 簇占满时平均 GHz", "Avg GHz, P cluster full"))
                    Text(T("占满时用到的最高档", "Highest step when full"))
                    Text(T("整机平均 W", "Avg total W"))
                }
                .font(.caption).foregroundStyle(.secondary)
                Divider()
                ForEach(rows, id: \.level) { r in
                    GridRow {
                        LevelChip(level: r.level)
                        Text(String(format: "%.0f%%", 100 * r.seconds / tot) + T("（", " (") + Overview.span(r.seconds).text + T("）", ")"))
                        Text(r.fullGHz.map { String(format: "%.2f", $0) } ?? T("没有占满过", "never full")).foregroundStyle(r.fullGHz == nil ? .secondary : .primary)
                        Text(r.fullCap.map { String(format: "%.2f", $0) } ?? "–")
                        Text(r.watts.map { String(format: "%.1f", $0) } ?? "–")
                    }
                    .font(.system(size: 12)).monospacedDigit()
                }
            }
            if rows.isEmpty { Text(T("这段时间还没有数据。", "No data in this time range yet.")).font(.caption).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// 最近 8 次等级变化，每条写持续了多久（到下一次变化为止）
struct EventList: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let ev = engine.thermalEvents
        VStack(alignment: .leading, spacing: 6) {
            Text(T("等级变化记录", "Level changes")).font(.subheadline.weight(.semibold))
            if ev.isEmpty {
                Text(T("开始记录以来等级没有变过。", "The level hasn't changed since recording started.")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(ev.indices, id: \.self) { i in
                let e = ev[i]
                HStack(spacing: 6) {
                    Text(stamp(e.ts)).foregroundStyle(.secondary).monospacedDigit()
                    LevelChip(level: e.from)
                    Text("→")
                    LevelChip(level: e.to)
                    Text(i == 0 ? T("至今", "until now") : T("持续 ", "lasted ") + Overview.span(ev[i - 1].ts - e.ts).text).foregroundStyle(.secondary)
                }
                .font(.system(size: 12))
            }
        }
    }

    /// 今天的只写时刻，更早的加上日期
    private func stamp(_ ts: Double) -> String {
        let d = Date(timeIntervalSince1970: ts)
        return Calendar.current.isDateInToday(d) ? d.formatted(date: .omitted, time: .standard) : d.formatted(.dateTime.month(.defaultDigits).day().hour().minute())
    }
}
