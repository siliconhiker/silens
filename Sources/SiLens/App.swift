import AppKit
import SiLensCore
import SwiftUI

@main
struct SiLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var engine = Engine()

    var body: some Scene {
        Window("SiLens", id: "main") {
            RootView(delegate: delegate)
                .environmentObject(engine)
                .frame(minWidth: 760, minHeight: 540)
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in engine.refresh(force: true) }
        }
        .defaultSize(width: 960, height: 680)
        // 关掉窗口后 App 留在菜单栏里继续记
        MenuBarExtra {
            MenuContent().environmentObject(engine)
        } label: {
            MenuLabel(state: engine.menu, supported: engine.profile != nil)
        }
    }
}

struct RootView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var engine: Engine
    let delegate: AppDelegate

    var body: some View {
        Group {
            MainView()
        }
        // 切语言时 Engine 先改进程级的当前语言再发布变化；id 让整棵视图重建（各视图的文字都是在 body 里现取的）
        .id(engine.language)
        .onAppear {
            delegate.engine = engine
            // 窗口关掉以后，从菜单栏或再次打开 App 要能把窗口叫回来。只有视图拿得到“打开窗口”这个动作，存一份给 AppDelegate 用
            delegate.reopen = { [openWindow] in openWindow(id: "main") }
            if ProcessInfo.processInfo.environment["SILENS_SNAPSHOT"] == nil {
                delegate.showInDock()
            }
            engine.refresh(force: true)
            #if DEBUG
            DevSnapshot.schedule(engine)
            #endif
        }
    }
}

#if DEBUG
/// 开发用：设了 SILENS_SNAPSHOT=<png 路径> 时，等 SILENS_SNAPSHOT_DELAY 秒（默认 50，等第一个分摊周期）后
/// 强制刷新一次，把主窗口画成 PNG 然后退出。屏幕关着、窗口被挡住时 screencapture 拍不到，这个照样能拍
@MainActor enum DevSnapshot {
    static func schedule(_ engine: Engine) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SILENS_SNAPSHOT"] else { return }
        let delay = Double(env["SILENS_SNAPSHOT_DELAY"] ?? "") ?? 50
        // SILENS_SNAPSHOT_DARK=1：用深色外观拍；SILENS_SNAPSHOT_ACTIVATE=1：拍前把窗口提到前台（选中行只有窗口在前台时才是深蓝底）
        if env["SILENS_SNAPSHOT_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            engine.refresh(force: true)
            // SILENS_SNAPSHOT_SIZE=宽x高：先把窗口改成这个大小，好拍到要往下滚才看得见的部分
            if let sz = env["SILENS_SNAPSHOT_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), sz.count == 2 {
                NSApp.windows.first(where: { $0.canBecomeMain })?.setContentSize(NSSize(width: sz[0], height: sz[1]))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                // SILENS_SNAPSHOT_SCROLL=0…1：把内容区滚到这个位置（窗口高不过屏幕，长页面靠这个拍下半截）
                if let f = Double(env["SILENS_SNAPSHOT_SCROLL"] ?? ""), let root = NSApp.windows.first(where: { $0.canBecomeMain })?.contentView {
                    func scrollViews(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrollViews) }
                    if let sv = scrollViews(root).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
                       let doc = sv.documentView {
                        let y = max(0, doc.frame.height - sv.contentView.bounds.height) * f
                        sv.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? y : doc.frame.height - sv.contentView.bounds.height - y))
                        sv.reflectScrolledClipView(sv.contentView)
                    }
                }
            }
            if env["SILENS_SNAPSHOT_ACTIVATE"] != nil {
                NSApp.activate(ignoringOtherApps: true)
                if let w = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    w.makeKeyAndOrderFront(nil)
                    // 像用户点过一样让表格拿到焦点，选中行才是强调色
                    func table(_ v: NSView) -> NSTableView? { (v as? NSTableView) ?? v.subviews.lazy.compactMap(table).first }
                    if let c = w.contentView, let t = table(c) { w.makeFirstResponder(t) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                // 表格（NSTableView）的行 cacheDisplay 画不出来：SILENS_SNAPSHOT=window 时只打印窗口号，
                // 留 20 秒给外面用 screencapture -l 拍
                if path == "window", let w = NSApp.windows.first(where: { $0.canBecomeMain }) {
                    func dump(_ v: NSView, _ d: Int) { guard d < 7 else { return }; print(String(repeating: " ", count: d), type(of: v), v.frame); v.subviews.forEach { dump($0, d + 1) } }
                    if env["SILENS_SNAPSHOT_DUMP"] != nil, let c = w.contentView { print("window", w.frame); dump(c, 0) }
                    if env["SILENS_SNAPSHOT_APPS"] != nil {
                        for a in engine.apps where a.klass != .otherUser {
                            let t = a.table
                            print(String(format: "APP\t%@\t%.1f\t%.2f\t%.0f\t%.3f\t%@\t%@\t%.1f\t%@\t%d",
                                         a.name, t?.cpuPct ?? -1, t?.ipc ?? -1, (t?.memBytes ?? 0) / 1_048_576, a.share?.totalW ?? -1,
                                         t?.schedWait.map { String(format: "%.2f", $0) } ?? "-", t?.verdict.label.zh ?? "-", a.idleWakeupsPerSec,
                                         a.key.id, a.procs?.count ?? 0) + (a.hasUnreadable ? "\tMIXED" : ""))
                        }
                    }
                    print("WID \(w.windowNumber)"); fflush(stdout)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { exit(0) }
                    return
                }
                guard let view = NSApp.windows.first(where: { $0.canBecomeMain })?.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(2) }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                exit(0)
            }
        }
    }
}
#endif

struct MenuLabel: View {
    @ObservedObject var state: MenuState
    let supported: Bool

    var body: some View {
        HStack(spacing: 4) {
            if let icon = Self.icon { Image(nsImage: icon) }
            Text(state.title).monospacedDigit()
            if state.dot { Text("●").font(.system(size: 7)).foregroundStyle(Theme.warn) }
        }
    }

    /// 菜单栏图标：设计稿里的单色模板图（assets/brand/silens_menubar_template.svg），打包时拷进 Resources。
    /// 标成模板图后系统按菜单栏的深浅色自动着色。用 swift run 开发时没有这个文件，只显示读数
    static let icon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 16, height: 16)
        return image
    }()
}

struct MenuContent: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var engine: Engine

    var body: some View {
        Button(T("打开窗口", "Open Window")) {
            NSApp.setActivationPolicy(.regular)
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Text(T("窗口关着时仍在记录", "Keeps recording while the window is closed")).font(.caption)
        Divider()
        Button(T("退出", "Quit")) { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor var engine: Engine?

    @MainActor var reopen: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)), name: NSWindow.willCloseNotification, object: nil)
    }

    @MainActor func showInDock() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 关掉主窗口后自动从程序坞隐藏，只留在顶部菜单栏后台记录（最小化时仍保留在程序坞）
    @objc private func windowWillClose(_ note: Notification) {
        guard let w = note.object as? NSWindow, w.canBecomeMain else { return }
        DispatchQueue.main.async {
            let hasMain = NSApp.windows.contains { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
            if !hasMain { NSApp.setActivationPolicy(.accessory) }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            MainActor.assumeIsolated {
                showInDock()
                reopen?()
            }
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { engine?.recorder.stop() }
    }
}
