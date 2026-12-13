import Foundation
import IOKit

/// 这台机器是什么：用来挑芯片配置和屏幕标定。
public struct Machine: Sendable {
    /// SoC 的平台名，如 "t8142"（M5）。读自 IORegistry 根节点的 platform-name，比 “Apple M5” 这种市场名稳定：
    /// 同一个市场名下的 Pro / Max 是不同的 SoC，电源轨也不同
    public var platform: String
    /// 机型，如 "Mac17,3"。屏幕标定跟机型走：同一颗芯片装在不同机器里，屏幕不一样
    public var model: String
    /// 给人看的名字，如 "Apple M5"
    public var brand: String
    public var osVersion: String

    public static let current: Machine = {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(root) }
        func prop(_ key: String) -> String {
            guard let v = IORegistryEntryCreateCFProperty(root, key as CFString, nil, 0)?.takeRetainedValue() else { return "" }
            if let d = v as? Data { return String(decoding: d.prefix { $0 != 0 }, as: UTF8.self) }
            return (v as? String) ?? ""
        }
        // 开发时用：POWERSPLIT_PLATFORM=t8103 可以在这台机器上看“别的芯片”会走到哪条路
        let platform = ProcessInfo.processInfo.environment["POWERSPLIT_PLATFORM"] ?? prop("platform-name").lowercased()
        return Machine(platform: platform, model: sysctl("hw.model"),
                       brand: sysctl("machdep.cpu.brand_string"), osVersion: sysctl("kern.osproductversion"))
    }()

    static func sysctl(_ name: String) -> String {
        var n = 0
        sysctlbyname(name, nil, &n, nil, 0)
        guard n > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: n)
        sysctlbyname(name, &buf, &n, nil, 0)
        return String(cString: buf)
    }
}
