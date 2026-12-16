import SiLensCore
import SwiftUI

/// 侧栏的页：实时三页、长期两页、高级一页（方案“结论”第 7 条）
enum Page: String, CaseIterable, Identifiable, Hashable {
    case overview, power, apps, diagnose, ranking, rails
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .power: T("功耗、散热与降频", "Power & Heat")
        case .apps: T("各 App", "Apps")
        case .diagnose: T("耗电诊断", "Battery Diagnosis")
        case .ranking: T("耗电排行", "Energy Ranking")
        case .rails: T("电源轨读数", "Rail Readings")
        }
    }

    var icon: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .power: "bolt"
        case .apps: "square.grid.2x2"
        case .diagnose: "stethoscope"
        case .ranking: "list.number"
        case .rails: "waveform.path.ecg"
        }
    }

    /// 时间窗只对这几页有意义；别的页工具栏上不放
    var usesWindow: Bool { self == .overview || self == .power || self == .apps || self == .diagnose }
}

/// 主窗口：左侧栏，右边一页；工具栏放共用时间窗和整机瓦数
struct MainView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        NavigationSplitView {
            List(selection: $engine.page) {
                Section(T("实时", "Live")) { rows([.overview, .power, .apps]) }
                Section(T("长期", "History")) { rows([.diagnose, .ranking]) }
                Section(T("高级", "Advanced")) { rows([.rails]) }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
            .safeAreaInset(edge: .bottom) { SidebarFooter() }
        } detail: {
            Group {
                // 表格自己会滚动，放进 ScrollView 会被压扁，所以这一页不套
                if engine.page == .apps {
                    AppsView()
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if let err = engine.error { Text(err.text).foregroundStyle(Theme.bad) }
                            page
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .navigationTitle(engine.page.title)
            .toolbar {
                if engine.page.usesWindow {
                    ToolbarItem {
                        Picker(T("时间窗", "Time window"), selection: $engine.window) {
                            ForEach(Engine.windows, id: \.self) { Text(windowLabel($0)).tag($0) }
                        }
                        .pickerStyle(.segmented).fixedSize()
                    }
                }
                ToolbarItem { NowWatts(state: engine.menu) }
            }
        }
        .onAppear { engine.markFindingsSeen() }
    }

    private func rows(_ ps: [Page]) -> some View {
        ForEach(ps) { p in
            Label(p.title, systemImage: p.icon).tag(p)
        }
    }

    @ViewBuilder private var page: some View {
        switch engine.page {
        case .overview: OverviewView()
        case .power:
            // 基础模式：没有芯片配置就没有分解树和堆叠图，但簇频率、热压力等级不靠配置，照常显示
            if engine.basicMode {
                VStack(alignment: .leading, spacing: 12) { BasicModeNote(); Divider().padding(.vertical, 6); ThermalSection() }
            } else { PowerThermalView() }
        case .apps: EmptyView()
        case .diagnose: SummaryView()
        case .ranking: RankingView()
        case .rails: RailsView(all: engine.basicMode)
        }
    }
}

func windowLabel(_ s: Double) -> String {
    switch s {
    case 900: T("15 分钟", "15 min")
    case 3600: T("1 小时", "1 h")
    case 21_600: T("6 小时", "6 h")
    case 86_400: T("24 小时", "24 h")
    default: T("7 天", "7 d")
    }
}

/// 工具栏右侧：整机现在多少瓦，和菜单栏同一个数
struct NowWatts: View {
    @ObservedObject var state: MenuState
    var body: some View {
        // 宽度按“88.8 W”留足：工具栏项的宽度在第一次布局时定下，读数从一位数变两位数时不会跟着变宽，会压到旁边的时间窗上
        Text(state.title).font(.system(size: 13, weight: .semibold)).monospacedDigit()
            .lineLimit(1).frame(minWidth: 62, alignment: .trailing).fixedSize()
            .help(T("整机功率，最近几秒的读数", "Whole-machine power, last few seconds"))
    }
}

/// 侧栏底部：机型、芯片配置状态、语言、数据位置
struct SidebarFooter: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("\(engine.machine.brand) · \(engine.machine.model)").font(.caption).foregroundStyle(.secondary)
            if engine.basicMode {
                Text(T("基础模式", "Basic mode")).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.warn.opacity(0.2)))
                    .help(T("这颗芯片（平台名 \(engine.machine.platform)）还没有芯片配置：能看整机功耗、按内核估算的排行和睡眠耗电，没有分解和依赖电源轨的判断。适配步骤见仓库的 docs/adapting-a-chip.md",
                            "This chip (platform \(engine.machine.platform)) has no chip profile yet: you get whole-machine power, a ranking from the kernel's estimates and sleep drain, but no breakdown or rail-based checks. See docs/adapting-a-chip.md in the repo to add one"))
            } else if let p = engine.profile, !p.verifiedModels.contains(engine.machine.model) {
                Text(T("这份芯片配置没有在这个机型上核对过", "This chip profile hasn't been checked on this model")).font(.caption).foregroundStyle(Theme.warn)
            }
            Picker(T("语言", "Language"), selection: $engine.language) {
                Text(T("跟随系统", "System")).tag(Language.system)
                Text("中文").tag(Language.zh)
                Text("English").tag(Language.en)
            }
            .labelsHidden().controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}

/// 还没做的页
struct Pending: View {
    let step: Int
    var body: some View {
        Text(T("这一页在第 \(step) 步做。", "This page comes in step \(step).")).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 200)
    }
}

struct BasicModeNote: View {
    @EnvironmentObject var engine: Engine
    var body: some View {
        Text(T("这颗芯片还没有芯片配置，没有分解树和各块的数。整机功耗在工具栏上，电源轨的原始读数在“电源轨读数”；下面的频率和热压力不靠芯片配置，照常显示（温度要芯片配置才知道读哪几个传感器）。",
               "This chip has no chip profile yet, so there's no breakdown tree or per-part data. Whole-machine power is in the toolbar and raw rail readings are under Rail Readings. Clock speeds and thermal pressure below don't need a profile and work as usual (temperatures need one to know which sensors to read)."))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
