import AppKit
import PowerSplitCore
import SwiftUI

@main
struct PowerSplitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var engine = Engine()

    var body: some Scene {
        Window("功耗拆解", id: "main") {
            RootView(delegate: delegate)
                .environmentObject(engine)
                .frame(minWidth: 880, minHeight: 640)
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in engine.refresh(force: true) }
        }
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
            if engine.profile != nil { ContentView() } else { UnsupportedView() }
        }
        .onAppear {
            delegate.engine = engine
            // 窗口关掉以后，点 Dock 图标或者再次打开 App 要能把窗口叫回来。只有视图拿得到“打开窗口”这个动作，存一份给 AppDelegate 用
            delegate.reopen = { [openWindow] in openWindow(id: "main") }
            engine.refresh(force: true)
        }
    }
}

struct MenuLabel: View {
    @ObservedObject var state: MenuState
    let supported: Bool

    var body: some View { Text(supported ? state.title : "⚡︎").monospacedDigit() }
}

struct MenuContent: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var engine: Engine

    var body: some View {
        Button("打开窗口") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Text("窗口关着时仍在记录").font(.caption)
        Divider()
        Button("退出") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor var engine: Engine?

    @MainActor var reopen: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { MainActor.assumeIsolated { reopen?() } }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { engine?.recorder?.save() }
    }
}
