import AppKit
import PowerSplitCore
import SwiftUI

@main
struct PowerSplitApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var engine = Engine()

    var body: some Scene {
        Window("功耗拆解", id: "main") {
            Group {
                if engine.profile != nil { ContentView() } else { UnsupportedView() }
            }
            .environmentObject(engine)
            .frame(minWidth: 880, minHeight: 640)
            .onAppear { delegate.engine = engine; engine.refresh(force: true) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in engine.refresh(force: true) }
        }
        // 关掉窗口后 App 留在菜单栏里继续记
        MenuBarExtra {
            MenuContent().environmentObject(engine)
        } label: {
            Text(engine.profile == nil ? "⚡︎" : engine.menuTitle).monospacedDigit()
        }
    }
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { engine?.recorder?.save() }
    }
}
