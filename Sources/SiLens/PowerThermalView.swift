import SiLensCore
import SwiftUI

/// 第二页“功耗、散热与降频”：上半是功耗（分解树、说明、堆叠图、跳变和归因），下半是散热与降频（ThermalView.swift）
struct PowerThermalView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let tree = engine.tree() {
                TreeView(root: tree)
                footnote
                PartNotes()
            } else {
                Text(T("正在等第一个读数（约 30 秒）…", "Waiting for the first reading (about 30 s)…")).foregroundStyle(.secondary).frame(height: 80)
            }
            ChartView()
            JumpsBar()
            if let c = engine.comparison { AttributionView(c: c) }
            Divider().padding(.vertical, 6)
            ThermalSection()
        }
    }

    /// 屏幕按曲线的估算不画成格子，写在脚注里，免得把估算和实测混在一层
    private var footnote: some View {
        let recent = engine.recent, wt = max(1e-9, recent.reduce(0) { $0 + $1.dt })
        let off = recent.reduce(0) { $0 + $1.off * $1.dt } / wt
        var s = T("格子的宽度是占整机的比例，取最近 30 秒的平均。实测 = 有传感器直接量；推断 = 读数是实测，归属是按负载对出来的；差值 = 两个实测相减；估算 = 没有读数，按经验值算的。",
                  "Cell width is the share of the whole machine, averaged over the last 30 s. Measured = read directly from a sensor; Inferred = the reading is measured but its owner was matched by load; Difference = one measurement minus another; Estimate = no reading, worked out from typical values. ")
        if let last = recent.last {
            if let b = last.bright, let exp = engine.recorder.screenModel.value(brightness: b) {
                let srcName = engine.profile?.screen[engine.machine.model] != nil ? T("标定", "the calibration") : T("本机学到的曲线", "the curve learned on this Mac")
                if (engine.recorder.screenModel.screenOff ?? 0) > 0.05 {
                    s += String(format: T("现在亮度 %.0f%%，按%@“其他”应为 %.2f W（含不走主轨的常驻底数），实际 %.2f W。", "Brightness is %.0f%%; by %@ \"Other\" should be %.2f W (including the constant floor off the main rail), and it is %.2f W. "), b * 100, srcName, exp, off)
                } else {
                    s += String(format: T("现在亮度 %.0f%%，按%@屏幕这一块应为 %.2f W，“其他”实际 %.2f W。", "Brightness is %.0f%%; by %@ the screen should be %.2f W, and \"Other\" is %.2f W. "), b * 100, srcName, exp, off)
                }
            } else if let b = last.bright {
                s += String(format: T("现在亮度 %.0f%%。这个亮度还没有屏幕曲线（标定或者本机用电池时自学），“其他”里屏幕占多少拆不出来。", "Brightness is %.0f%%. There's no screen curve for this brightness yet (calibrated, or learned on battery on this Mac), so the screen's share of \"Other\" can't be split out. "), b * 100)
            }
            if last.src != 0 && (last.acLoss ?? 0) > 0.01 {
                s += last.src == 2
                    ? T("正在充电：整机读数不含充进电芯的功率，但含输入降压和充电电路的损耗；这部分按适配器总输入估算，单独拆成“输入损耗”一格，已经从“其他”里扣掉。",
                        "Charging: the whole-machine reading excludes the power going into the battery but includes the input step-down and charging-circuit loss; that loss is estimated from total adapter input, shown as its own \"Input loss\" cell and taken out of \"Other\".")
                    : T("接着电源：输入端的转换损耗按整机功率估算，单独拆成“输入损耗”一格，已经从“其他”里扣掉。", "On AC: the input conversion loss is estimated from total power, shown as its own \"Input loss\" cell and taken out of \"Other\". ")
            } else if last.src == 1 {
                if engine.profile?.acInputLoss != nil {
                    s += T("接着电源：输入端的转换损耗按整机功率估算，单独拆成“输入损耗”一格，已经从“其他”里扣掉。", "On AC: the input conversion loss is estimated from total power, shown as its own \"Input loss\" cell and taken out of \"Other\". ")
                } else {
                    s += T("接着电源：整机在适配器输入侧测量，含输入端转换损耗（该芯片尚未标定拆分），“其他”会偏大；想看屏幕占多少，用电池时看。", "On AC: the whole machine is measured on the adapter input side and includes the input conversion loss (not yet calibrated for this chip), so \"Other\" reads high. Check on battery to see the screen's share. ")
                }
            }
            if last.src == 2 && (last.acLoss ?? 0) <= 0.01 { s += T("正在充电：这颗芯片没有配置输入损耗系数，没有拆，“其他”会偏大，比屏幕本身多 2 W 左右也正常。想看屏幕占多少，用电池时看。", "Charging: this chip has no input-loss coefficient configured, so the loss isn't split out and \"Other\" reads high; 2 W or so above the screen itself is normal. Check on battery to see the screen's share.") }
        }
        return Text(s).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}


/// 树下的各块构成说明：文字来自芯片配置的 liveNotes，变量填最近 30 秒的读数；缺变量的那条整条不显示
struct PartNotes: View {
    @EnvironmentObject var engine: Engine
    @AppStorage("partNotesOpen") private var open = false

    var body: some View {
        if let notes = engine.profile?.liveNotes, !notes.isEmpty {
            DisclosureGroup(T("各块里有什么", "What each part holds"), isExpanded: $open) {
                let en = Lang.english
                let last = engine.points.last?.ts ?? 0
                let vars = LiveText.vars(recent: engine.points.filter { $0.ts > last - 30 }, blockIDs: engine.profile?.blockIDs ?? [],
                                         screen: engine.recorder.screenModel, restBase: engine.profile?.restBaseWatts)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, n in
                        let items = n.items.compactMap { LiveText.render($0, english: en, vars) }
                        let lead = n.lead.flatMap { LiveText.render($0, english: en, vars) }
                        if lead != nil || !items.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(en ? (n.titleEn ?? n.title) : n.title).font(.system(size: 11, weight: .semibold))
                                if let lead { Text(lead) }
                                ForEach(Array(items.enumerated()), id: \.offset) { _, t in
                                    HStack(alignment: .firstTextBaseline, spacing: 4) { Text("•"); Text(t).frame(maxWidth: .infinity, alignment: .leading) }
                                }
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}
