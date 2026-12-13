import SiLensCore
import SwiftUI

/// 自动找到的跳变：点一下就拿跳变前 4 分钟和后 4 分钟比
struct JumpsBar: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        HStack(spacing: 6) {
            if engine.jumps.isEmpty {
                Text("当前时间窗里没有找到明显的跳变（前后 4 分钟平均相差 0.8 W 以上）。").foregroundStyle(.secondary)
            } else {
                Text("自动找到的跳变（点一下看是谁）：").foregroundStyle(.secondary)
                ForEach(engine.jumps) { j in
                    Button { engine.compare(j) } label: {
                        Text(hm(j.t) + " ") + Text(String(format: "%@%.1f W", j.delta > 0 ? "+" : "−", abs(j.delta)))
                            .foregroundColor(j.delta > 0 ? .red : .green)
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
                Text("基线 \(hm(c.base.lowerBound))–\(hm(c.base.upperBound)) 对比 \(hm(c.after.lowerBound))–\(hm(c.after.upperBound))").font(.headline)
                Spacer()
                Button("收起") { engine.comparison = nil }.buttonStyle(.link)
            }
            Text(Attribution.explain(c)).font(.system(size: 13)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if c.total != nil {
                HStack(alignment: .top, spacing: 22) {
                    table("功耗分解的各块（W）", c.parts.map { ($0, Palette.color($0.id, in: engine.parts) as Color?) }, unit: "", digits: 2, comparable: true, empty: "")
                    table("GPU（App，W）", c.gpu.items.prefix(8).map { ($0, nil) }, unit: "", digits: 2, comparable: c.gpu.comparable,
                          empty: c.gpu.n.base + c.gpu.n.after == 0 ? "两段都没有逐进程记录" : "两段都没有明显占用")
                    table("CPU（App，W）", c.cpu.items.prefix(8).map { ($0, nil) }, unit: "", digits: 2, comparable: c.cpu.comparable,
                          empty: c.cpu.n.base + c.cpu.n.after == 0 ? "两段都没有逐进程记录" : "两段都没有明显占用")
                }
                Text("各块和各 App 都是两段各自按时长加权的平均功率。App 的瓦数是把 CPU、GPU 那几路电源轨的实测按内核记的能量（CPU）或 GPU 时间（GPU）分下去的估算，不含降压转换损耗；读不到的进程（root、别的用户）和空闲底数不分给任何 App。“主轨其余”里有降压转换的损耗，SoC 里哪块一涨它也跟着涨。")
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
                Text("基线"); Text("对比"); Text("变化")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            Divider()
            if rows.isEmpty { Text(empty).foregroundStyle(.secondary).gridCellColumns(4).gridCellAnchor(.leading) }
            ForEach(rows, id: \.0.id) { item, color in
                GridRow {
                    HStack(spacing: 5) {
                        if let color { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9) }
                        Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
                    }
                    Text(String(format: f, item.base))
                    Text(String(format: f, item.after))
                    if comparable {
                        Text((item.delta > 0 ? "+" : item.delta < 0 ? "−" : "") + String(format: "%.\(digits)f", abs(item.delta)))
                            .foregroundColor(item.delta > 0.005 ? .red : item.delta < -0.005 ? .green : .secondary)
                    } else { Text("–").foregroundStyle(.secondary) }
                }
            }
        }
        .font(.system(size: 12)).monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
