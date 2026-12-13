import Combine
import PowerSplitCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var engine: Engine
    @State private var showRails = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let err = engine.error { Text(err).foregroundStyle(.red) }
                if let tree = engine.tree() {
                    TreeView(root: tree)
                    footnote
                } else {
                    Text("正在等第一个读数（约 5 秒）…").foregroundStyle(.secondary).frame(height: 120)
                }
                Divider()
                ChartView()
                JumpsBar()
                if let c = engine.comparison { AttributionView(c: c) }
                DisclosureGroup("各路电源轨的原始读数", isExpanded: $showRails) {
                    if showRails { RailsView() }
                }
                .font(.system(size: 12))
            }
            .padding(16)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("整机功耗分解").font(.title2).fontWeight(.semibold)
            Text("\(engine.profile?.name ?? "") · \(engine.machine.model)").foregroundStyle(.secondary)
            if let p = engine.profile, !p.verifiedModels.contains(engine.machine.model) {
                Text("这份芯片配置没有在这个机型上核对过").foregroundStyle(.orange)
                    .help("电源轨的归属是在 \(p.verifiedModels.joined(separator: "、")) 上对出来的。同一颗芯片装在别的机型里，电源轨大概率一样，但屏幕不一样")
            }
            Spacer()
            Picker("", selection: $engine.window) {
                Text("15 分钟").tag(900.0); Text("1 小时").tag(3600.0); Text("6 小时").tag(21600.0)
            }
            .pickerStyle(.segmented).fixedSize()
        }
    }

    /// 屏幕按标定的估算不画成格子，写在脚注里，免得把估算和实测混在一层
    private var footnote: some View {
        let recent = engine.recent, off = recent.reduce(0) { $0 + $1.off } / Double(max(1, recent.count))
        var s = "格子的宽度是占整机的比例，取最近 30 秒的平均。实测 = 有传感器直接量；推断 = 读数是实测，归属是按负载对出来的；差值 = 两个实测相减。"
        if let b = recent.last?.bright {
            if let cal = engine.profile?.screen[engine.machine.model], cal.totalKey == engine.profile?.keys.total.first, let exp = cal.expected(brightness: b) {
                s += String(format: "现在亮度 %.0f%%，按标定屏幕这一块应为 %.2f W，“其他”实际 %.2f W。", b * 100, exp, off)
                if recent.last?.ac == true { s += "接着电源时“其他”里还多出输入端的转换损耗。" }
            } else {
                s += String(format: "现在亮度 %.0f%%。这个机型没有屏幕标定，“其他”里屏幕占多少拆不出来。", b * 100)
            }
        }
        return Text(s).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// 没有这颗芯片的配置时显示：把机器信息和所有功率键的读数摆出来，这就是适配新芯片的起点
struct UnsupportedView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("还不支持这颗芯片").font(.title2).fontWeight(.semibold)
                Text("平台名 \(engine.machine.platform) · 机型 \(engine.machine.model) · \(engine.machine.brand) · macOS \(engine.machine.osVersion)").textSelection(.enabled)
                Text("功耗分解靠的是“哪个 SMC 键是哪一路电源轨”的对应关系，每种芯片都不一样，要在那种芯片上用负载实验对出来。现有配置：\(ChipRegistry.loadAll().map { "\($0.name)（\($0.platforms.joined(separator: "、"))）" }.joined(separator: "、"))。适配步骤见仓库的 docs/adapting-a-chip.md；写好的配置放进 \(ChipRegistry.userDirectory.path) 后重开 App 就能用，不需要重新编译。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Divider()
                Text("这台机器上 SMC 的功率键（P 开头、flt 类型），每 2 秒刷新：").font(.headline)
                RailsView(all: true)
            }
            .padding(16)
        }
    }
}

/// SMC 功率键的实时读数。all = true 时列出全部 P 开头的键（没有芯片配置时用）
struct RailsView: View {
    @EnvironmentObject var engine: Engine
    var all = false
    @State private var values: [(String, Double)] = []
    @State private var keys: [SMC.Key] = []
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 3) {
                ForEach(values, id: \.0) { k, v in
                    HStack(spacing: 6) {
                        Text(k).fontWeight(.medium)
                        Text(String(format: "%.3f W", v)).foregroundStyle(v >= 0.05 ? .primary : .secondary)
                        if let b = engine.profile?.blocks.first(where: { $0.keys.contains(k) }) { Text(b.name).foregroundStyle(.secondary) }
                    }
                }
            }
            .font(.system(size: 11.5, design: .monospaced))
            Button("拷贝为 JSON") {
                let obj: [String: Any] = ["platform": engine.machine.platform, "model": engine.machine.model, "brand": engine.machine.brand,
                                          "os": engine.machine.osVersion, "watts": Dictionary(uniqueKeysWithValues: values)]
                if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(String(decoding: d, as: UTF8.self), forType: .string)
                }
            }
            .controlSize(.small)
        }
        .onAppear { read() }
        .onReceive(timer) { _ in read() }
    }

    private func read() {
        if all {
            if keys.isEmpty { keys = SMC.floatKeys { $0.hasPrefix("P") } }
            values = keys.compactMap { k in SMC.read(k).map { (k.name, $0) } }.sorted { $0.0 < $1.0 }
        } else {
            values = (engine.recorder?.rails ?? [:]).sorted { $0.key < $1.key }
        }
    }
}
