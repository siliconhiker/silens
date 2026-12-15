import AppKit
import CoreGraphics
import Foundation

/// 一个 App 在一个分摊周期里的状态
public enum AppState: Int, Codable, Sendable, CaseIterable {
    /// 会话活跃、有屏幕亮着、没锁屏，并且这个周期里它当过激活的 App
    case foreground = 0
    /// 同上，不是激活的 App，但有窗口没被别的窗口挡住的部分够大（分屏、外接屏、画中画）
    case visible = 1
    /// 会话活跃、有屏幕亮着、没锁屏，没有窗口露在外面
    case background = 2
    /// 锁屏、所有屏幕都熄了（包括合盖且没接外接屏却没睡着）、或者切到了别的用户
    case unattended = 3

    public var label: LocalizedText { [L("前台", "Foreground"), L("可见", "Visible"), L("后台", "Background"), L("无人值守", "Unattended")][rawValue] }
}

/// 跟踪“有没有人在用、谁在前台”。全部靠系统通知，不轮询；窗口可见性在每个周期结束时查一次。
///
/// 通知在主线程到达；采样线程在周期结束时读一份快照（加锁）。电源插拔、锁屏、熄屏、入睡这些低频事件会回调
/// onCut，让采样线程立刻结束当前周期，这样一个周期里“电源状态”和“有没有人在用”不会变
public final class Presence: @unchecked Sendable {
    public enum Cut: Sendable { case lock, unlock, screensOff, screensOn, willSleep, didWake, session, power }

    private let lock = NSLock()
    private var locked = false
    private var screensAsleep = false
    private var sessionActive = true
    private var asleep = false
    private var frontmost: String?
    /// 这个周期里当过前台的 App（bundle id）
    private var frontSet: Set<String> = []
    private var observers: [NSObjectProtocol] = []
    /// 在主线程上调用；接收方自己切到采样队列
    public var onCut: (@Sendable (Cut) -> Void)?

    public init() {}

    public func start() {
        let ws = NSWorkspace.shared.notificationCenter, dc = DistributedNotificationCenter.default()
        func on(_ c: NotificationCenter, _ name: Notification.Name, _ f: @escaping (Notification) -> Void) {
            observers.append(c.addObserver(forName: name, object: nil, queue: .main, using: f))
        }
        frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let f = frontmost { frontSet.insert(f) }
        on(ws, NSWorkspace.didActivateApplicationNotification) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            self?.lock.withLock {
                self?.frontmost = id
                if let id, self?.attendedLocked == true { self?.frontSet.insert(id) }
            }
        }
        on(dc, Notification.Name("com.apple.screenIsLocked")) { [weak self] _ in self?.set(\.locked, true, .lock) }
        on(dc, Notification.Name("com.apple.screenIsUnlocked")) { [weak self] _ in self?.set(\.locked, false, .unlock) }
        on(ws, NSWorkspace.screensDidSleepNotification) { [weak self] _ in self?.set(\.screensAsleep, true, .screensOff) }
        on(ws, NSWorkspace.screensDidWakeNotification) { [weak self] _ in self?.set(\.screensAsleep, false, .screensOn) }
        on(ws, NSWorkspace.sessionDidResignActiveNotification) { [weak self] _ in self?.set(\.sessionActive, false, .session) }
        on(ws, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] _ in self?.set(\.sessionActive, true, .session) }
        on(ws, NSWorkspace.willSleepNotification) { [weak self] _ in self?.set(\.asleep, true, .willSleep) }
        on(ws, NSWorkspace.didWakeNotification) { [weak self] _ in self?.set(\.asleep, false, .didWake) }
    }

    private func set(_ kp: ReferenceWritableKeyPath<Presence, Bool>, _ v: Bool, _ cut: Cut) {
        let changed: Bool = lock.withLock {
            guard self[keyPath: kp] != v else { return false }
            self[keyPath: kp] = v
            return true
        }
        if changed { onCut?(cut) }
    }

    /// 调用方已持锁
    private var attendedLocked: Bool { !locked && !screensAsleep && sessionActive && !asleep }

    public struct Snapshot: Sendable {
        /// 有人在用：会话活跃、没锁屏、有屏幕亮着
        public var attended: Bool
        public var frontSet: Set<String>
        public var asleep: Bool
    }

    /// 这个周期开始时“有没有人在用”。锁屏、熄屏这些事件会先改状态、再让采样线程结束周期，
    /// 所以结束的那个周期要用开始时的状态，不能用现在的
    private var periodAttended: Bool?

    /// 结束一个周期：返回这个周期（按开始时的状态）的快照，并为下一个周期记下现在的状态、把“当过前台的集合”重置为当前的前台 App
    public func endPeriod() -> Snapshot {
        let anyScreenOn = Displays.builtinOn || Displays.externalOn
        return lock.withLock {
            let now = attendedLocked && anyScreenOn
            let s = Snapshot(attended: periodAttended ?? now, frontSet: frontSet, asleep: asleep)
            periodAttended = now
            frontSet = []
            if now, let f = frontmost { frontSet.insert(f) }
            return s
        }
    }

    // MARK: 窗口可见性

    public struct Window: Sendable {
        public var pid: Int32
        public var layer: Int
        public var rect: CGRect
        public var alpha: Double
        public init(pid: Int32, layer: Int, rect: CGRect, alpha: Double) { self.pid = pid; self.layer = layer; self.rect = rect; self.alpha = alpha }
    }

    /// 当前屏幕上的窗口，从前到后。只取所属进程、层、位置大小、透明度，不取标题，不需要录屏权限
    public static func windows() -> [Window] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let b = w[kCGWindowBounds as String] as? [String: Any], let rect = CGRect(dictionaryRepresentation: b as CFDictionary)
            else { return nil }
            return Window(pid: pid, layer: layer, rect: rect, alpha: (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        }
    }

    /// 哪些进程有窗口“露在外面”。纯函数。
    ///
    /// 系统给的列表不剔除被挡住的窗口，所以自己算遮挡：按从前到后的顺序，每个普通窗口（第 0 层）减去它前面所有
    /// 不透明普通窗口覆盖的部分，剩下的面积不小于自身的 15% 或者不小于 150×150 点才算露在外面。
    /// 小于 100×100 点的窗口和几乎透明的窗口不算（很多 App 会开 1×1 的隐藏辅助窗口）。
    /// 浮动层（画中画等，层号 1–100）里不小于 150×100 点的窗口直接算露在外面。
    /// 面积用 24×24 的格点采样算，十几个窗口时一次不到 1 毫秒
    public static func visiblePids(_ windows: [Window]) -> Set<Int32> {
        var out: Set<Int32> = []
        var occluders: [CGRect] = []
        for w in windows {
            if w.layer > 0 && w.layer <= 100 {
                if w.rect.width >= 150 && w.rect.height >= 100 && w.alpha > 0.05 { out.insert(w.pid) }
                continue
            }
            guard w.layer == 0, w.rect.width >= 100, w.rect.height >= 100, w.alpha > 0.05 else { continue }
            let n = 24
            var free = 0
            for i in 0..<n {
                for j in 0..<n {
                    let p = CGPoint(x: w.rect.minX + (Double(i) + 0.5) * w.rect.width / Double(n),
                                    y: w.rect.minY + (Double(j) + 0.5) * w.rect.height / Double(n))
                    if !occluders.contains(where: { $0.contains(p) }) { free += 1 }
                }
            }
            let frac = Double(free) / Double(n * n)
            if frac >= 0.15 || frac * w.rect.width * w.rect.height >= 150 * 150 { out.insert(w.pid) }
            if w.alpha > 0.95 { occluders.append(w.rect) }
        }
        return out
    }
}
