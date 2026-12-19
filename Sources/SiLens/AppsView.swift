import SiLensCore
import SwiftUI

/// 第三页“各 App”：一行一个应用组，可以展开看子进程；默认 8 列，其余在表头右键里打开；选中一行在下面的检查条里看全部字段。
/// 字段和判定和看板 index.html 的 #apps 一样；排序只留默认列里有的指标
struct AppsView: View {
    @EnvironmentObject var engine: Engine
    @SceneStorage("appTableColumns") private var columns = TableColumnCustomization<AppItem>()
    @State private var selection: AppItem.ID?
    @State private var bottomHeight: CGFloat = 120

    var body: some View {
        let items = AppItem.build(engine.appRows)
        VStack(alignment: .leading, spacing: 8) {
            if let err = engine.error { Text(err.text).foregroundStyle(Theme.bad) }
            if let c = engine.clamp { ClampBanner(c: c) }
            HStack(spacing: 10) {
                Picker(T("排序", "Sort by"), selection: $engine.appSort) {
                    ForEach(AppSort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu).frame(width: 170)
                Spacer()
                Legend()
            }
            table(items)
            // 表下面的检查条和说明放进一个有高度上限的滚动区：窗口矮时不把整页撑高（页面不套 ScrollView）
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let item = Self.find(selection, in: items) { Inspector(item: item) }
                    SplitNote()
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomHeight = $0 }
            }
            .frame(height: min(bottomHeight, 260))
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if DEBUG
        // 截图用：SILENS_SNAPSHOT_SELECT=n 选中第 n 行，好拍到检查条
        .onChange(of: engine.appRows.count) { debugSelect() }
        #endif
    }

    #if DEBUG
    private func debugSelect() {
        guard selection == nil, let n = Int(ProcessInfo.processInfo.environment["SILENS_SNAPSHOT_SELECT"] ?? ""), n < engine.appRows.count else { return }
        selection = engine.appRows[n].key.id
    }
    #endif

    /// 选中的那一行（可能是子进程行，或者折叠行里的子进程）
    static func find(_ id: AppItem.ID?, in items: [AppItem]) -> AppItem? {
        guard let id else { return nil }
        for i in items {
            if i.id == id { return i }
            if let hit = find(id, in: i.children ?? []) { return hit }
        }
        return nil
    }

    /// 理想宽度按 960 宽的窗口放得下默认 8 列定；窗口更宽时各列自动拉伸
    private func table(_ items: [AppItem]) -> some View {
        Table(items, children: \.children, selection: $selection, columnCustomization: $columns) {
            Group {
                TableColumn("App") { (i: AppItem) in NameCell(item: i, selected: i.id == selection) }
                    .width(min: 130, ideal: 138).customizationID("app").disabledCustomizationBehavior(.visibility)
                TableColumn(T("判定", "Verdict")) { (i: AppItem) in VerdictCell(item: i) }
                    .width(min: 60, ideal: 72).customizationID("verdict")
                TableColumn("CPU") { (i: AppItem) in CPUCell(item: i, scale: max(100, engine.appRows.map { $0.table?.cpuPct ?? $0.cpuPct }.max() ?? 100)) }
                    .width(min: 88, ideal: 88).customizationID("cpu")
                TableColumn(T("走势", "Trend")) { (i: AppItem) in SparkCell(values: i.app.flatMap { engine.sparks[$0.key] }) }
                    .width(min: 60, ideal: 80).customizationID("spark").defaultVisibility(.hidden)
                TableColumn("GPU") { (i: AppItem) in NumCell(text: i.app.flatMap { $0.gpuPct >= 0.5 ? String(format: "%.0f%%", $0.gpuPct) : nil }) }
                    .width(min: 36, ideal: 38).customizationID("gpu")
                TableColumn("ANE") { (i: AppItem) in NumCell(text: i.app.flatMap { $0.aneModelW >= 0.0005 ? String(format: "%.0f mW", 1000 * $0.aneModelW) : nil }) }
                    .width(min: 50, ideal: 60).customizationID("ane").defaultVisibility(.hidden)
            }
            Group {
                TableColumn(T("功耗", "Power")) { (i: AppItem) in PowerCell(item: i, basicMode: engine.basicMode, total: engine.recentMean(30) { $0.total } ?? 0) }
                    .width(min: 72, ideal: 78).customizationID("power")
                TableColumn(T("累计能耗", "Energy")) { (i: AppItem) in NumCell(text: i.app.flatMap { a in engine.appEnergy[a.key.id].map(wh) }) }
                    .width(min: 60, ideal: 64).customizationID("energy")
                TableColumn("IPC") { (i: AppItem) in IPCCell(item: i) }
                    .width(min: 40, ideal: 50).customizationID("ipc").defaultVisibility(.hidden)
                TableColumn(T("内存", "Memory")) { (i: AppItem) in NumCell(text: i.memBytes.map(mem)) }
                    .width(min: 56, ideal: 58).customizationID("mem")
                TableColumn(T("磁盘", "Disk")) { (i: AppItem) in DiskCell(item: i) }
                    .width(min: 60, ideal: 76).customizationID("disk").defaultVisibility(.hidden)
                TableColumn(T("排队", "Wait")) { (i: AppItem) in NumCell(text: i.schedWait.map { String(format: "%.0f%%", 100 * $0) }) }
                    .width(min: 44, ideal: 50).customizationID("wait").defaultVisibility(.hidden)
                TableColumn(T("空闲唤醒", "Wakes/s")) { (i: AppItem) in WakeCell(item: i) }
                    .width(min: 50, ideal: 52).customizationID("wake")
            }
        }
        .frame(minHeight: 180)
    }
}

// MARK: 行

/// 表里的一行：App 主行、子进程行、“其余 N 类低活跃子进程”的折叠行
struct AppItem: Identifiable {
    enum Kind { case app(LiveApp), sub(LiveApp, AppTable.Sub), quiet(LiveApp, [AppTable.Sub]) }
    let id: String
    let kind: Kind
    var children: [AppItem]?

    var app: LiveApp? { if case .app(let a) = kind { return a }; return nil }

    var memBytes: Double? {
        switch kind {
        case .app(let a): a.table?.memBytes ?? a.memBytes
        case .sub(_, let s): s.memBytes
        case .quiet(_, let ss): ss.reduce(0) { $0 + $1.memBytes }
        }
    }

    var schedWait: Double? {
        switch kind {
        case .app(let a): a.table?.schedWait
        case .sub(_, let s): s.schedWait
        case .quiet: nil
        }
    }

    /// 子进程分两拨：前 4 个和有动静的（CPU ≥ 0.2%、内存 ≥ 50 MB、空闲唤醒 ≥ 0.5 次/秒、磁盘 ≥ 0.05 MB/s）直接列，
    /// 其余折成一行；只剩一个安静的就不折（和看板一样）
    static func build(_ apps: [LiveApp]) -> [AppItem] {
        apps.map { a in
            let subs = a.procs?.subs ?? []
            guard subs.count > 1 else { return AppItem(id: a.key.id, kind: .app(a), children: nil) }
            var active: [AppTable.Sub] = [], quiet: [AppTable.Sub] = []
            for (i, s) in subs.enumerated() {
                let busy = i < 4 || s.cpuPct >= 0.2 || s.memBytes >= 0.05 * 1_073_741_824 || s.idleWakeupsPerSec >= 0.5 || s.diskBps >= 0.05 * 1_048_576
                if busy { active.append(s) } else { quiet.append(s) }
            }
            if quiet.count == 1 { active += quiet; quiet = [] }
            var kids = active.map { AppItem(id: a.key.id + "/" + $0.name, kind: .sub(a, $0), children: nil) }
            if !quiet.isEmpty {
                kids.append(AppItem(id: a.key.id + "/…", kind: .quiet(a, quiet),
                                    children: quiet.map { AppItem(id: a.key.id + "/" + $0.name, kind: .sub(a, $0), children: nil) }))
            }
            return AppItem(id: a.key.id, kind: .app(a), children: kids)
        }
    }
}

func mem(_ b: Double) -> String {
    let g = b / 1_073_741_824
    return g >= 1 ? String(format: "%.2f GB", g) : String(format: "%.0f MB", b / 1_048_576)
}

func wh(_ x: Double) -> String { x >= 0.1 ? String(format: "%.2f Wh", x) : String(format: "%.1f mWh", 1000 * x) }

// MARK: 单元格

struct NumCell: View {
    let text: String?
    var tip: String = ""
    var body: some View {
        Text(text ?? "–").monospacedDigit().lineLimit(1).foregroundStyle(text == nil ? .tertiary : .primary)
            .frame(maxWidth: .infinity, alignment: .trailing).help(tip)
    }
}

struct NameCell: View {
    let item: AppItem
    /// 选中与否由表格传进来（不读环境，见 b6184b8 的崩溃）
    var selected = false

    var body: some View {
        switch item.kind {
        case .app(let a):
            let info = AppInfo.info(key: a.key.id, fallbackName: GroupKeyer.displayName(key: a.key.id)?.text ?? a.name)
            // 选中行的底色是深蓝（窗口在前台时），蓝字会看不清：选中时改用 .primary，表格会把它画成白字（窗口不在前台、底色变浅灰时画成黑字）
            let color: AnyShapeStyle = selected ? AnyShapeStyle(.primary)
                : AnyShapeStyle(a.klass == .system ? Theme.systemApp : a.dockApp ? Theme.visibleApp : Theme.backgroundApp)
            HStack(spacing: 6) {
                if let icon = info.icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
                else { Image(systemName: a.klass == .system ? "gearshape" : "terminal").foregroundStyle(.secondary).frame(width: 16) }
                Text(info.name).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
                if a.klass != .system, let n = a.procs?.count, n > 1 {
                    Text(T("\(n) 进程", "\(n) procs")).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .help(AppInfo.card(name: info.name, klass: a.klass == .system ? .system : a.dockApp ? .visible : .background,
                               procName: nil, nproc: a.procs?.count ?? 1, what: info.what, category: info.category,
                               vendor: info.vendor, bundleID: info.bundleID, path: info.path, source: info.source).text)
        case .sub(let a, let s):
            HStack(spacing: 4) {
                Text(s.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if s.count > 1 { Text("×\(s.count)").font(.caption2).foregroundStyle(.tertiary) }
            }
            .help(T("\(s.name)（\(s.count) 个进程，归属 \(a.name)）", "\(s.name) (\(s.count) processes, part of \(a.name))"))
        case .quiet(_, let ss):
            Text(T("其余 \(ss.count) 类低活跃子进程（\(ss.reduce(0) { $0 + $1.count }) 个）", "\(ss.count) more quiet kinds (\(ss.reduce(0) { $0 + $1.count }) processes)"))
                .foregroundStyle(.tertiary).lineLimit(1)
        }
    }
}

struct VerdictCell: View {
    let item: AppItem

    var body: some View {
        switch item.kind {
        case .app(let a):
            if let v = a.table?.verdict {
                Text(v.label.text).font(.system(size: 11, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Theme.tone(v.tone)))
                    .help(v.why.text)
            }
        case .sub(let a, let s):
            let parts = [
                (a.table?.cpuPct ?? 0) >= 0.5 && s.cpuPct >= 0.1 ? T("占主项 CPU \(Int(min(100, (100 * s.cpuPct / (a.table?.cpuPct ?? 1)).rounded())))%", "\(Int(min(100, (100 * s.cpuPct / (a.table?.cpuPct ?? 1)).rounded())))% of the app's CPU") : nil,
                (a.table?.memBytes ?? 0) >= 0.05 * 1_073_741_824 && s.memBytes >= 0.02 * 1_073_741_824 ? T("内存 \(Int(min(100, (100 * s.memBytes / (a.table?.memBytes ?? 1)).rounded())))%", "\(Int(min(100, (100 * s.memBytes / (a.table?.memBytes ?? 1)).rounded())))% of its memory") : nil,
            ].compactMap { $0 }
            Text(T("子进程", "child")).font(.caption2).foregroundStyle(.secondary)
                .padding(.horizontal, 5).overlay(Capsule().stroke(.quaternary))
                .help(parts.isEmpty ? (s.count > 1 ? T("共 \(s.count) 个子进程", "\(s.count) child processes") : T("子进程", "Child process")) : parts.joined(separator: " · "))
        case .quiet: EmptyView()
        }
    }
}

/// CPU 占用条：橙色是 P 核上的时间、青色是 E 核上的；系统账户的组读不到 P / E 分开的时间，条不分段
struct CPUCell: View {
    let item: AppItem
    let scale: Double

    var body: some View {
        let (cpu, ps): (Double, Double?) = {
            switch item.kind {
            case .app(let a): (a.table?.cpuPct ?? a.cpuPct, a.table?.pShare)
            case .sub(_, let s): (s.cpuPct, s.pShare)
            case .quiet(_, let ss): (ss.reduce(0) { $0 + $1.cpuPct }, nil)
            }
        }()
        HStack(spacing: 6) {
            GeometryReader { g in
                let w = g.size.width * min(1, cpu / scale)
                HStack(spacing: 0) {
                    if let ps {
                        Rectangle().fill(Theme.pCore).frame(width: w * ps)
                        Rectangle().fill(Theme.eCore).frame(width: w * (1 - ps))
                    } else {
                        Rectangle().fill(Theme.idle).frame(width: w)
                    }
                }
            }
            .frame(height: 6).background(Capsule().fill(.quaternary.opacity(0.5))).clipShape(Capsule())
            Text(String(format: "%.1f%%", cpu)).monospacedDigit().frame(width: 46, alignment: .trailing)
        }
        .help(ps.map { T(String(format: "P 核 %.0f%% · E 核 %.0f%%", 100 * $0, 100 * (1 - $0)), String(format: "P cores %.0f%% · E cores %.0f%%", 100 * $0, 100 * (1 - $0))) } ?? "")
    }
}

struct SparkCell: View {
    let values: [Double]?

    var body: some View {
        if let v = values, v.contains(where: { $0 > 0 }) {
            let hi = max(100, v.max() ?? 100)
            GeometryReader { g in
                Path { p in
                    for (i, x) in v.enumerated() {
                        let pt = CGPoint(x: g.size.width * Double(i) / Double(max(1, v.count - 1)), y: g.size.height * (1 - x / hi))
                        i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                    }
                }
                .stroke(Theme.pCore, lineWidth: 1)
            }
            .frame(height: 16)
            .help(T("最近 60 个周期（每 30 秒一个点）的 CPU 占用，纵轴最少到 100%", "CPU over the last 60 periods (one point every 30 s); the axis goes to at least 100%"))
        } else {
            Text("–").foregroundStyle(.tertiary)
        }
    }
}

/// 表格的格子不用 @EnvironmentObject：macOS 的 Table 有时在环境还没传下来时就先画格子，读环境对象会直接崩溃。要用的值由外面传进来
struct PowerCell: View {
    let item: AppItem
    let basicMode: Bool
    /// 最近 30 秒的整机功率，W
    let total: Double

    var body: some View {
        switch item.kind {
        case .app(let a):
            if let s = a.share, basicMode {
                // 基础模式：没有电源轨可校准，这是内核模型自己的数（M5 上约为实测的 1.6 倍），只用来排先后，不和整机实测比
                Text(s.totalW >= 0.995 ? String(format: "%.2f W", s.totalW) : String(format: "%.0f mW", 1000 * s.totalW)).monospacedDigit()
                    .foregroundStyle(.secondary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .help(T(String(format: "估算：内核能耗模型给它记的 CPU %.3f W、GPU %.3f W，没经过电源轨校准（这颗芯片还没有芯片配置），只用来排先后", s.cpuW + s.aneW, s.gpuW),
                            String(format: "Estimate: the kernel's energy model gives it CPU %.3f W and GPU %.3f W, not calibrated against power rails (this chip has no profile yet); use it only to rank apps", s.cpuW + s.aneW, s.gpuW)))
            } else if let s = a.share {
                HStack(spacing: 4) {
                    Text(s.totalW >= 0.995 ? String(format: "%.2f W", s.totalW) : String(format: "%.0f mW", 1000 * s.totalW)).monospacedDigit()
                    if total > 0 { Text(String(format: "%.0f%%", 100 * s.totalW / total)).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(T(String(format: "CPU %.3f W", s.cpuW + s.aneW) + (s.aneW > 0.0005 ? String(format: "（其中 ANE %.3f W）", s.aneW) : "") + String(format: " + GPU %.3f W（实测减底数，按模型能耗比例分）；对照：模型给它记的 CPU %.3f W、GPU %.3f W", s.gpuW, a.cpuModelW, a.gpuModelW),
                        String(format: "CPU %.3f W", s.cpuW + s.aneW) + (s.aneW > 0.0005 ? String(format: " (ANE %.3f W of it)", s.aneW) : "") + String(format: " + GPU %.3f W (measured minus baseline, shared by the energy model); for comparison, the model's own figure: CPU %.3f W, GPU %.3f W", s.gpuW, a.cpuModelW, a.gpuModelW)))
            } else {
                NumCell(text: nil)
            }
        case .sub(_, let s):
            Text(T("并入主项", "in app")).foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .trailing)
                .help(T(String(format: "功耗按应用组归入主行（内核模型记该子进程 CPU %.3f W）", s.modelW), String(format: "Power is counted per app group on the main row (the kernel's model gives this child %.3f W of CPU)", s.modelW)))
        case .quiet: EmptyView()
        }
    }
}

struct IPCCell: View {
    let item: AppItem

    var body: some View {
        let v: (Double?, Double?, Double?) = {
            switch item.kind {
            case .app(let a): (a.table?.ipc, a.table?.ipcP, a.table?.ipcE)
            case .sub(_, let s): (s.ipc, s.ipcP, s.ipcE)
            case .quiet: (nil, nil, nil)
            }
        }()
        NumCell(text: v.0.map { String(format: "%.2f", $0) },
                tip: T("P 核 ", "P ") + (v.1.map { String(format: "%.2f", $0) } ?? "–") + " · " + T("E 核 ", "E ") + (v.2.map { String(format: "%.2f", $0) } ?? "–"))
    }
}

struct DiskCell: View {
    let item: AppItem

    var body: some View {
        switch item.kind {
        case .app(let a):
            let t = a.diskReadBps + a.diskWriteBps
            NumCell(text: t >= 0.005 * 1_048_576 ? String(format: "%.2f MB/s", t / 1_048_576) : nil,
                    tip: T(String(format: "读 %.2f MB/s · 写 %.2f MB/s", a.diskReadBps / 1_048_576, a.diskWriteBps / 1_048_576),
                           String(format: "read %.2f MB/s · write %.2f MB/s", a.diskReadBps / 1_048_576, a.diskWriteBps / 1_048_576)))
        case .sub(_, let s): NumCell(text: s.diskBps >= 0.005 * 1_048_576 ? String(format: "%.2f MB/s", s.diskBps / 1_048_576) : nil)
        case .quiet: EmptyView()
        }
    }
}

struct WakeCell: View {
    let item: AppItem

    var body: some View {
        switch item.kind {
        case .app(let a):
            let all = a.table?.wakeupsPerSec ?? a.wakeupsPerSec
            var tip = T(String(format: "全部唤醒 %.0f 次/秒", all), String(format: "All wake-ups %.0f/s", all))
            if a.klass != .system, let p = a.procs {
                tip += T(String(format: "，估算落在 P 核上的 %.0f 次/秒", p.pWakeupsPerSec), String(format: ", about %.0f/s of them on P cores", p.pWakeupsPerSec))
                if let w = p.wakeProc { tip += T("；组里唤醒最多的进程是 \(w)", "; the process in this group that wakes most: \(w)") }
            }
            return AnyView(NumCell(text: a.idleWakeupsPerSec >= 0.5 ? String(format: "%.0f", a.idleWakeupsPerSec) : nil, tip: tip))
        case .sub(_, let s):
            return AnyView(NumCell(text: s.idleWakeupsPerSec >= 0.5 ? String(format: "%.0f", s.idleWakeupsPerSec) : nil,
                                   tip: T(String(format: "全部唤醒 %.0f 次/秒", s.wakeupsPerSec), String(format: "All wake-ups %.0f/s", s.wakeupsPerSec))))
        case .quiet: return AnyView(EmptyView())
        }
    }
}

// MARK: 表头上的图例、检查条、表下说明

struct Legend: View {
    var body: some View {
        HStack(spacing: 8) {
            Text(T("可见 App", "Apps")).foregroundStyle(Theme.visibleApp)
            Text("/").foregroundStyle(.tertiary)
            Text(T("后台进程", "Background")).foregroundStyle(Theme.backgroundApp)
            Text("/").foregroundStyle(.tertiary)
            Text(T("系统账户", "System")).foregroundStyle(Theme.systemApp)
        }
        .font(.caption.weight(.semibold))
        .help(T("名字的颜色：蓝色是有 Dock 图标的 App，灰色是当前用户的后台或菜单栏进程，绿色是系统账户的底层服务（Overview 里把后两类合称“用户不可见的”）",
                "Name colors: blue is an app with a Dock icon, gray is a background or menu bar process of the current user, green is a system service running under a system account (Overview counts the last two as “Background”)"))
    }
}

/// 选中一行时列出全部字段（包括默认没显示的列和判定用的中间量）
struct Inspector: View {
    @EnvironmentObject var engine: Engine
    let item: AppItem

    var body: some View {
        let rows = fields
        VStack(alignment: .leading, spacing: 6) {
            if case .app(let a) = item.kind, let v = a.table?.verdict {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(v.label.text).font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Theme.tone(v.tone)))
                    Text(v.why.text).font(.callout).lineLimit(3)
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 14, alignment: .leading)], alignment: .leading, spacing: 3) {
                ForEach(rows, id: \.0) { r in
                    HStack {
                        Text(r.0).foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        Text(r.1).monospacedDigit()
                    }
                    .font(.system(size: 11.5))
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
    }

    private var fields: [(String, String)] {
        let pct = { (x: Double?) in x.map { String(format: "%.1f%%", $0) } ?? "–" }
        let n2 = { (x: Double?) in x.map { String(format: "%.2f", $0) } ?? "–" }
        switch item.kind {
        case .app(let a):
            let t = a.table, p = a.procs
            var out: [(String, String)] = [
                ("CPU", pct(t?.cpuPct)), (T("P 核占用", "P-core use"), pct(p == nil ? nil : t?.pCpuPct)), ("GPU", pct(a.gpuPct)),
                ("ANE", String(format: "%.0f mW", 1000 * a.aneModelW)),
                (engine.basicMode ? T("功耗（估算）", "Power (estimate)") : T("功耗", "Power"), a.share.map { String(format: "%.3f W", $0.totalW) } ?? "–"),
                (T("累计能耗", "Energy"), engine.appEnergy[a.key.id].map(wh) ?? "–"),
                ("IPC", n2(t?.ipc)), ("IPC P", n2(t?.ipcP)), ("IPC E", n2(t?.ipcE)),
                (T("等效 GHz", "Effective GHz"), n2(p?.ghz)),
                (T("内存", "Memory"), mem(t?.memBytes ?? a.memBytes)),
                (T("磁盘 读 / 写", "Disk read / write"), String(format: "%.2f / %.2f MB/s", a.diskReadBps / 1_048_576, a.diskWriteBps / 1_048_576)),
                (T("排队", "Wait"), t?.schedWait.map { String(format: "%.0f%%", 100 * $0) } ?? "–"),
                (T("空闲唤醒 / 全部唤醒", "Idle / all wake-ups"), String(format: "%.1f / %.0f /s", a.idleWakeupsPerSec, t?.wakeupsPerSec ?? a.wakeupsPerSec)),
            ]
            if let p {
                out += [(T("最忙的进程", "Busiest process"), pct(p.peakProcPct)), (T("缺页等待", "Page-fault wait"), pct(p.pagewaitPct)),
                        (T("换入页/秒", "Page-ins/s"), String(format: "%.0f", p.pageinsPerSec)),
                        (T("P 核上的唤醒（估算）", "Wake-ups on P (est.)"), String(format: "%.0f /s", p.pWakeupsPerSec)),
                        (T("进程数", "Processes"), "\(p.count)")]
            }
            if p != nil, a.hasUnreadable { out.append((T("组里有读不到的进程", "Has unreadable processes"), T("是：CPU 和内存取两份里大的", "yes: CPU and memory take the larger of the two counts"))) }
            return out
        case .sub(_, let s):
            return [("CPU", pct(s.cpuPct)), (T("P 核占用", "P-core use"), pct(s.pCpuPct)), ("IPC", n2(s.ipc)), ("IPC P", n2(s.ipcP)), ("IPC E", n2(s.ipcE)),
                    (T("内存", "Memory"), mem(s.memBytes)), (T("磁盘", "Disk"), String(format: "%.2f MB/s", s.diskBps / 1_048_576)),
                    (T("排队", "Wait"), String(format: "%.0f%%", 100 * s.schedWait)),
                    (T("空闲唤醒 / 全部唤醒", "Idle / all wake-ups"), String(format: "%.1f / %.0f /s", s.idleWakeupsPerSec, s.wakeupsPerSec)),
                    (T("模型功率（对照）", "Model power (reference)"), String(format: "%.3f W", s.modelW)), (T("进程数", "Processes"), "\(s.count)")]
        case .quiet(_, let ss):
            return [(T("子进程种类", "Kinds"), "\(ss.count)"), ("CPU", pct(ss.reduce(0) { $0 + $1.cpuPct })), (T("内存", "Memory"), mem(ss.reduce(0) { $0 + $1.memBytes }))]
        }
    }
}

/// 表下的拆分说明：四路实测 = 底数 + 表里列出的 + 没列出的进程和内核
struct SplitNote: View {
    @EnvironmentObject var engine: Engine
    @AppStorage("appsHelpOpen") private var helpOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if engine.basicMode {
                Text(T("这颗芯片还没有芯片配置：“功耗”列是内核能耗模型的估算，没经过电源轨校准，通常偏高，只用来排先后，不能和工具栏上的整机实测相加对比。",
                       "This chip has no chip profile yet: the Power column is the kernel energy model's estimate, not calibrated against power rails. It usually reads high; use it only to rank apps, not to add up against the measured whole-machine figure in the toolbar."))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let s = engine.split, s.rails > 0 {
                // “表里列出的”就是眼前这张表各行相加（前 25 行，含读不到名字的临时行），三项相加等于四路实测
                let shownW = engine.appRows.reduce(0) { $0 + ($1.share?.totalW ?? 0) }
                let other = max(0, s.rails - s.floorW - shownW)
                let f = { (k: String) in String(format: "%.2f", s.floors[k] ?? 0) }
                let total = engine.recentMean(30) { $0.total }.map { String(format: "%.2f W", $0) } ?? "–"
                Text(T(String(format: "P 核（含 ANE）+ E 核 + CPU 缓存 + GPU 四路实测 %.2f W = 底数 %.2f W（关不掉：P %@、E %@、缓存 %@、GPU %@；%@）+ 表里列出的 App 和系统进程 %.2f W + 没列出的进程和内核 %.2f W。整机 %@，其余是屏幕、内存、SSD、无线等，见“功耗、散热与降频”。",
                                       s.rails, s.floorW, f("cpu_p"), f("cpu_e"), f("sram"), f("gpu"), Overview.floorSource(s.floorOverall).zh, shownW, other, total),
                       String(format: "P cores (incl. ANE) + E cores + CPU cache + GPU, measured: %.2f W = baseline %.2f W (can't be saved: P %@, E %@, cache %@, GPU %@; %@) + apps and system processes listed in the table %.2f W + unlisted processes and the kernel %.2f W. Whole Mac %@; the rest is the screen, memory, SSD, wireless and so on; see “Power & Heat”.",
                              s.rails, s.floorW, f("cpu_p"), f("cpu_e"), f("sram"), f("gpu"), Overview.floorSource(s.floorOverall).en, shownW, other, total)))
            }
            DisclosureGroup(T("这张表怎么看", "How to read this table"), isExpanded: $helpOpen) {
            Text(T("选中一行看全部字段；在表头上点右键可以打开更多列（走势、ANE、IPC、磁盘、排队）。CPU 100% 表示跑满一个核。“功耗”是 P 核（ANE 也在这一路）、E 核、CPU 缓存、GPU 四路实测功率减去底数后，按各应用组的模型能耗比例分给它的部分，所以已经包含它用 ANE 的电，大致是关掉它能省的电；不含屏幕、内存等整机部分。“累计能耗”按工具栏的时间窗算。“排队”是可运行时间里没排上核的比例；所有 App 同时很高时看表格上方的提示。排查待机耗电时把排序切到“空闲唤醒”或“累计能耗”。",
                   "Select a row to see every field; right-click the table header to show more columns (trend, ANE, IPC, disk, wait). CPU 100% means one core fully busy. “Power” is the measured power of the P cores (the ANE shares this rail), E cores, CPU cache and GPU, minus their baseline, shared out to each app group by the chip's energy model. So it already includes the app's ANE use, and is roughly what quitting the app would save. Screen, memory and other whole-machine parts aren't included. “Energy” covers the time window in the toolbar. “Wait” is the share of time an app was ready to run but had no core; if every app shows it high at once, see the notice above the table. To hunt down battery drain while idle, sort by “Idle wake-ups” or “Energy”."))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
    }
}
