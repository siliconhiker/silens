import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt

/// 两种时钟。都不受改系统时间影响：
/// - `uptime`：mach_absolute_time，机器睡着时不走。采样间隔、周期时长都用它
/// - `continuous`：mach_continuous_time，睡着时也走。两者的差变大了，就是中间睡过一觉
public enum Clock {
    private static let tick: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom) / 1e9
    }()
    public static var uptime: Double { Double(mach_absolute_time()) * tick }
    public static var continuous: Double { Double(mach_continuous_time()) * tick }
    /// 到现在为止睡掉的总时长（秒）
    public static var slept: Double { continuous - uptime }
    /// rusage 里的时间字段是 mach tick，换成秒
    public static func seconds(ticks: UInt64) -> Double { Double(ticks) * tick }
    public static var wall: Double { Date().timeIntervalSince1970 }
}

/// 内置屏。外接屏当主屏时 CGMainDisplayID 指向外接屏，读亮度、调亮度都要明确找内置屏
public enum Displays {
    public static func online() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &n) == .success else { return [] }
        return Array(ids.prefix(Int(n)))
    }
    public static var builtin: CGDirectDisplayID? { online().first { CGDisplayIsBuiltin($0) != 0 } }
    /// 内置屏亮着（在线、没熄屏）。合盖时内置屏不在在线列表里
    public static var builtinOn: Bool { builtin.map { CGDisplayIsAsleep($0) == 0 } ?? false }
    /// 有外接屏亮着
    public static var externalOn: Bool { online().contains { CGDisplayIsBuiltin($0) == 0 && CGDisplayIsAsleep($0) == 0 } }
}

/// 内置屏的亮度（0–1，系统亮度滑块的位置，不是尼特数）。读写都走私有框架 DisplayServices；
/// 用 dlopen 在运行时找，将来系统拿掉它，这里返回 nil，别的功能不受影响
public enum Brightness {
    private typealias Getter = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias Setter = @convention(c) (UInt32, Float) -> Int32
    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter = handle.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: Getter.self) }
    private static let setter = handle.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: Setter.self) }

    public static func get() -> Double? {
        var v: Float = -1
        guard let getter, let d = Displays.builtin, getter(d, &v) == 0, v >= 0 else { return nil }
        return Double(v)
    }

    @discardableResult
    public static func set(_ v: Double) -> Bool {
        guard let setter, let d = Displays.builtin else { return false }
        return setter(d, Float(v)) == 0
    }
}

/// 电池和电源。全部读自 AppleSmartBattery，不需要 root
public enum Battery {
    nonisolated(unsafe) private static let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))

    public enum Source: Int, Codable, Sendable { case battery = 0, ac = 1, charging = 2 }

    public struct State: Sendable, Equatable {
        public var source: Source
        /// 原始剩余容量和原始满充容量，mAh（库仑计）。百分比字段在 Apple Silicon 上不是 mAh，不能用
        public var rawCurrent: Double?
        public var rawMax: Double?
        public var volts: Double?
        /// 电池端功率（放电为正），W。只在用电池放电时有意义
        public var dischargeWatts: Double?
        /// 电量百分比（系统设置里显示的那个）
        public var percent: Int?
        /// 设计容量（mAh）、循环次数、设计循环寿命
        public var designCapacity: Double?
        /// 满充容量，mAh（BatteryData 的 FullChargeCapacity，没有时用 AppleRawMaxCapacity）
        public var fullCharge: Double?
        public var cycles: Int?
        public var designCycles: Int?
        /// 系统自己估计的剩余时间，分钟（接电源或者还没估出来时为 nil）
        public var osMinutes: Double?
        /// 电池健康 = 满充容量 ÷ 设计容量
        public var health: Double? { fullCharge.flatMap { m in designCapacity.map { m / $0 } } }
    }

    private static func prop(_ key: String) -> Any? {
        guard service != 0 else { return nil }
        return IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue()
    }

    /// 没有电池的机器（台式机）返回 nil
    public static func state() -> State? {
        guard service != 0 else { return nil }
        let ext = (prop("ExternalConnected") as? Bool) ?? false
        let charging = (prop("IsCharging") as? Bool) ?? false
        let data = prop("BatteryData") as? [String: Any]
        // 有的键只在 BatteryData 里（比如这台的 DesignCapacity），先看它再看顶层
        let num = { (k: String) in (data?[k] as? NSNumber)?.doubleValue ?? (prop(k) as? NSNumber)?.doubleValue }
        let mv = (prop("Voltage") as? NSNumber)?.doubleValue
        let ma = (prop("InstantAmperage") as? NSNumber)?.int64Value ?? (prop("Amperage") as? NSNumber)?.int64Value
        let v = mv.map { $0 / 1000 }
        var discharge: Double?
        if !ext, let v, let ma, ma < 0 { discharge = v * Double(-ma) / 1000 }
        return State(source: !ext ? .battery : charging ? .charging : .ac,
                     rawCurrent: (data?["AppleRawCurrentCapacity"] as? NSNumber)?.doubleValue ?? (prop("AppleRawCurrentCapacity") as? NSNumber)?.doubleValue,
                     rawMax: (data?["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue ?? (prop("AppleRawMaxCapacity") as? NSNumber)?.doubleValue,
                     volts: v, dischargeWatts: discharge,
                     percent: (prop("CurrentCapacity") as? NSNumber)?.intValue,
                     designCapacity: num("DesignCapacity"), fullCharge: num("FullChargeCapacity") ?? num("AppleRawMaxCapacity"),
                     cycles: (prop("CycleCount") as? NSNumber)?.intValue,
                     designCycles: (prop("DesignCycleCount9C") as? NSNumber)?.intValue,
                     // 65535 表示没有；刚睡醒时也会给出六万多分钟这样的数，所以只认 60 小时以内的
                     osMinutes: num("AvgTimeToEmpty").flatMap { !ext && $0 > 0 && $0 < 3600 ? $0 : nil })
    }

    /// USB-C 口向外供电的功率（W）。PowerOutDetails：每个正在向外供电的口一项，Watts 是 mW
    public static func usbOutWatts() -> Double {
        guard let arr = prop("PowerOutDetails") as? [[String: Any]] else { return 0 }
        return arr.reduce(0) { sum, port in
            guard let mw = (port["Watts"] as? NSNumber)?.doubleValue, mw > 0, mw < 200_000 else { return sum }
            return sum + mw / 1000
        }
    }
}

/// 旧名字留着，0.1.0 的调用点不用改
public enum USBOut {
    public static func watts() -> Double { Battery.usbOutWatts() }
}

/// 系统电源管理的状态
public enum PowerManagement {
    /// 有没有程序声明“不要自动熄屏”（播视频、开会、放幻灯片时都会有）
    public static var displaySleepPrevented: Bool {
        var st: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&st) == kIOReturnSuccess, let d = st?.takeRetainedValue() as? [String: Int] else { return false }
        return (d["PreventUserIdleDisplaySleep"] ?? 0) > 0
    }

    /// 开机以来的短暂唤醒（Dark Wake）次数，读 `pmset -g stats`。要起一个进程，只在入睡和唤醒时调用
    public static func darkWakeCount() -> Int? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "stats"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard let line = out.split(separator: "\n").first(where: { $0.hasPrefix("Dark Wake Count") }) else { return nil }
        return Int(line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "")
    }

    /// 距上次键盘、鼠标、触控板输入多少秒
    public static var secondsSinceInput: Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}

/// 每个逻辑核是 P 核还是 E 核，以及各簇累计的忙碌时间。
///
/// host_processor_info 按逻辑核编号给出累计 tick，但编号和核的类型怎么对应，系统没有接口直接说；
/// `hw.perflevel0/1` 只给核数。M5 上 0–5 号是 E 核、6–9 号是 P 核，和 perflevel 的顺序正好相反，
/// 所以从 IORegistry 的 cpus 节点读每个核的 cluster-type 和 logical-cpu-id 建表
public enum CPUTopology {
    public enum Kind: Sendable { case p, e }

    public static let kinds: [Int: Kind] = {
        var out: [Int: Kind] = [:]
        let match = IOServiceNameMatching("cpus")
        var it: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIODeviceTreePlane, IOOptionBits(kIORegistryIterateRecursively), &it) == KERN_SUCCESS else { return out }
        _ = match
        defer { IOObjectRelease(it) }
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            var name = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(e, &name)
            guard String(cString: name).hasPrefix("cpu"), String(cString: name) != "cpus" else { continue }
            guard let type = IORegistryEntryCreateCFProperty(e, "cluster-type" as CFString, nil, 0)?.takeRetainedValue() as? Data,
                  let idv = IORegistryEntryCreateCFProperty(e, "logical-cpu-id" as CFString, nil, 0)?.takeRetainedValue() as? NSNumber
            else { continue }
            out[idv.intValue] = type.first == UInt8(ascii: "P") ? .p : .e
        }
        return out
    }()

    /// 每个逻辑核的累计 tick：(忙, 全部)，单位 1/100 秒；下标就是逻辑核编号
    public static func coreTicks() -> [(busy: UInt32, total: UInt32)]? {
        var ncpu: natural_t = 0
        var info: processor_info_array_t?
        var cnt: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &ncpu, &info, &cnt) == KERN_SUCCESS, let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(cnt) * MemoryLayout<integer_t>.size)) }
        return (0..<Int(ncpu)).map { i in
            let base = i * Int(CPU_STATE_MAX)
            let t = { (s: Int32) in UInt32(bitPattern: info[base + Int(s)]) }
            let busy = t(CPU_STATE_USER) &+ t(CPU_STATE_SYSTEM) &+ t(CPU_STATE_NICE)
            return (busy, busy &+ t(CPU_STATE_IDLE))
        }
    }

    /// 两次 coreTicks 之间每个核的占用（0–1）。tick 是 32 位累计数，求差用环绕减法
    public static func coreLoads(_ cur: [(busy: UInt32, total: UInt32)], _ prev: [(busy: UInt32, total: UInt32)]) -> [Double] {
        zip(cur, prev).map { c, p in
            let t = Double(c.total &- p.total)
            return t > 0 ? min(1, Double(c.busy &- p.busy) / t) : 0
        }
    }

    /// 各簇所有核累计的忙碌时间（秒）。内核的 CPU tick 是 1/100 秒
    public static func busySeconds() -> (p: Double, e: Double)? {
        var ncpu: natural_t = 0
        var info: processor_info_array_t?
        var cnt: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &ncpu, &info, &cnt) == KERN_SUCCESS, let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(cnt) * MemoryLayout<integer_t>.size)) }
        var p = 0.0, e = 0.0
        for i in 0..<Int(ncpu) {
            let base = i * Int(CPU_STATE_MAX)
            let busy = UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]) &+ UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]) &+ UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            if kinds[i] == .p { p += Double(busy) / 100 } else { e += Double(busy) / 100 }
        }
        return (p, e)
    }
}
