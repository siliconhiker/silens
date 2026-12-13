import CoreGraphics
import Foundation
import IOKit

/// 屏幕亮度（0–1，系统亮度滑块的位置，不是尼特数）。读写都走私有框架 DisplayServices；
/// 用 dlopen 在运行时找，将来系统拿掉它，这里返回 nil，别的功能不受影响
public enum Brightness {
    private typealias Getter = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (UInt32, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Getter.self) }
    private static let setter = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Setter.self) }

    public static func get() -> Double? {
        var v: Float = -1
        guard let getter, getter(CGMainDisplayID(), &v) == 0, v >= 0 else { return nil }
        return Double(v)
    }

    @discardableResult
    public static func set(_ v: Double) -> Bool {
        guard let setter else { return false }
        return setter(CGMainDisplayID(), Float(v)) == 0
    }
}

/// USB-C 口向外供电的功率（W）。AppleSmartBattery 的 PowerOutDetails：每个正在向外供电的口一项，Watts 是 mW
public enum USBOut {
    private static let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))

    public static func watts() -> Double {
        guard battery != 0,
              let arr = IORegistryEntryCreateCFProperty(battery, "PowerOutDetails" as CFString, nil, 0)?.takeRetainedValue() as? [[String: Any]]
        else { return 0 }
        return arr.reduce(0) { sum, port in
            guard let mw = (port["Watts"] as? NSNumber)?.doubleValue, mw > 0, mw < 200_000 else { return sum }
            return sum + mw / 1000
        }
    }
}
