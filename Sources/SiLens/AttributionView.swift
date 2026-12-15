import SiLensCore
import SwiftUI

/// 自动找到的跳变：点一下就拿跳变前 4 分钟和后 4 分钟比
struct JumpsBar: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        HStack(spacing: 6) {
            if engine.jumps.isEmpty {
                Text(T("当前时间窗里没有找到明显的跳变（前后 4 分钟平均相差 0.8 W 以上）。", "No clear jumps in this time window (a change of 0.8 W or more between the 4-minute averages before and after).")).foregroundStyle(.secondary)
            } else {
                Text(T("自动找到的跳变（点一下看是谁）：", "Jumps found (click one to see who):")).foregroundStyle(.secondary)
                ForEach(engine.jumps) { j in
                    Button { engine.compare(j) } label: {
                        Text(hm(j.t) + " ") + Text(String(format: "%@%.1f W", j.delta > 0 ? "+" : "−", abs(j.delta)))
                            .foregroundColor(j.delta > 0 ? Theme.bad : Theme.ok)
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
            Spacer()
        }
        .font(.system(size: 12))
    }
}

struct AttributionView: View {
    @EnvironmentObject var engine: Engine
    let c: Comparison

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(T("基线 \(hm(c.base.lowerBound))–\(hm(c.base.upperBound)) 对比 \(hm(c.after.lowerBound))–\(hm(c.after.upperBound))",
                        "Baseline \(hm(c.base.lowerBound))–\(hm(c.base.upperBound)) vs \(hm(c.after.lowerBound))–\(hm(c.after.upperBound))")).font(.headline)
                Spacer()
                Button(T("收起", "Close")) { engine.comparison = nil }.buttonStyle(.link)
            }
            Text(Attribution.explain(c).text).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if c.total != nil {
                HStack(alignment: .top, spacing: 22) {
                    table(T("功耗分解的各块（W）", "Power parts (W)"), c.parts.map { ($0, Palette.color($0.id, in: engine.parts) as Color?) }, unit: "", digits: 2, comparable: true, empty: "")
                    table(T("GPU（App，W）", "GPU (apps, W)"), c.gpu.items.prefix(8).map { ($0, nil) }, unit: "", digits: 2, comparable: c.gpu.comparable,
                          empty: c.gpu.n.base + c.gpu.n.after == 0 ? T("两段都没有逐进程记录", "No per-process records in either span") : T("两段都没有明显占用", "Nothing notable in either span"))
                    table(T("CPU（App，W）", "CPU (apps, W)"), c.cpu.items.prefix(8).map { ($0, nil) }, unit: "", digits: 2, comparable: c.cpu.comparable,
                          empty: c.cpu.n.base + c.cpu.n.after == 0 ? T("两段都没有逐进程记录", "No per-process records in either span") : T("两段都没有明显占用", "Nothing notable in either span"))
                }
                Text(T("各块和各 App 都是两段各自按时长加权的平均功率。App 的瓦数是把 CPU、GPU 那几路电源轨的实测按芯片的功耗模型分到各应用组的估算，不含降压转换损耗；没列出的进程、内核和底数不分给任何 App。“主轨其余”里有降压转换的损耗，SoC 里哪块一涨它也跟着涨。",
                       "Parts and apps are duration-weighted average power over each span. App watts are estimates: the measured CPU and GPU rails split across app groups by the chip's power model, excluding step-down conversion loss. Unlisted processes, the kernel and the floor aren't given to any app. \"Rest of main rail\" holds the step-down conversion loss, so it rises whenever any part of the SoC does."))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }

    private func table(_ title: String, _ rows: [(Comparison.Item, Color?)], unit: String, digits: Int, comparable: Bool, empty: String) -> some View {
        let f = "%.\(digits)f" + (unit == "%" ? "%%" : "")
        return Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text(title).gridColumnAlignment(.leading)
                Text(T("基线", "Base")); Text(T("对比", "After")); Text(T("变化", "Change"))
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            Divider()
            if rows.isEmpty { Text(empty).foregroundStyle(.secondary).gridCellColumns(4).gridCellAnchor(.leading) }
            ForEach(rows, id: \.0.id) { item, color in
                GridRow {
                    HStack(spacing: 5) {
                        if let color { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9) }
                        Text(item.name.text).lineLimit(1).truncationMode(.middle).help(item.name.text)
                    }
                    Text(String(format: f, item.base))
                    Text(String(format: f, item.after))
                    if comparable {
                        Text((item.delta > 0 ? "+" : item.delta < 0 ? "−" : "") + String(format: "%.\(digits)f", abs(item.delta)))
                            .foregroundColor(item.delta > 0.005 ? Theme.bad : item.delta < -0.005 ? Theme.ok : .secondary)
                    } else { Text("–").foregroundStyle(.secondary) }
                }
            }
        }
        .font(.system(size: 12)).monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
