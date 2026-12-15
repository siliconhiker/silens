import Foundation

/// 一种芯片的全部“只对它成立”的知识：读哪些 SMC 键、哪一路电源轨供哪个模块、屏幕怎么标定。
/// 它是纯数据（Resources/chips/<平台名>.json），适配一种新芯片 = 新写一份 JSON，不改代码。
/// 每个字段的含义和怎么测出来，见 docs/adapting-a-chip.md。
public struct ChipProfile: Codable, Sendable {
    /// 配置格式的版本。字段有不兼容的改动时加一
    public var schema: Int
    public var id: String
    public var name: String
    /// 匹配哪些 SoC 平台名（Machine.platform），如 ["t8142"]
    public var platforms: [String]
    /// 在哪些机型上实测过。别的机型（同芯片）也能用，界面上会提示“未在这个机型上核对”
    public var verifiedModels: [String]
    public var keys: Keys
    /// 哪些 SMC 键算“一路电源轨”，正则，整个键名匹配
    public var railPattern: String
    /// 名字符合 railPattern 但不是电源轨的键（比如整机功率）
    public var railExclude: [String]
    /// 已经对出归属的模块，按堆叠图从下往上的顺序
    public var blocks: [Block]
    public var notes: Notes
    /// 屏幕标定，按机型（hw.model）存
    public var screen: [String: ScreenCalibration]

    // 以下是 0.2 加的可省字段，旧配置不写也能读（不改 schema）

    /// 降压转换损耗系数：有读数的各路每多 1 W，“主轨其余”里约多出多少瓦。只在换算“能多用多久”时用
    public var conversionLossRatio: Double?
    /// 各模块（按 block id）空闲底数的初值，W。自学的样本不够时用它
    public var idleBaselines: [String: Double]?
    /// GPU 那一路的峰值功率，W。给每个 GPU 客户端分到的功率封顶用
    public var gpuPeakWatts: Double?
    /// 把 Liquid Glass 调到最不透明后，WindowServer 的 GPU 功率下降的比例（0–1），在这种芯片上实测。没有就不报能省多少
    public var glassSavingRatio: Double?
    /// 电池的标称电压，按机型存，V。系统不报这个数，用来把 mAh 换成 Wh
    public var batteryNominalVolts: [String: Double]?
    /// 接电源（不在充电）时整机读数里多出的输入端转换损耗：整机低于 freeBelowWatts 时忽略，之后每多 1 W 多 perWatt W。估算
    public var acInputLoss: ACInputLoss?
    /// USB-C 口上有设备取电时的升压损耗，按固定值估算，W
    public var usbBoostLossWatts: Double?

    // 以下是 0.3 加的可省字段

    /// CLPC 隐藏能耗通道：按驱动包名和系统大版本给出 6 个通道号。对不上就不订阅
    public var clpc: [CLPC]?
    /// 温度分组（cpuP、cpuE、gpu、ane、skin、palm、battery），每组取最大值
    public var temperature: [String: TempGroup]?

    public struct CLPC: Codable, Sendable {
        /// AppleCLPC 驱动的 CFBundleIdentifier
        public var driver: String
        /// 通道号只在这个系统大版本上核对过
        public var osMajor: Int
        /// cpu gpu ane dram dcs pkg -> 通道号（十六进制字符串）
        public var channels: [String: String]
        public var ids: [String: UInt64] { channels.compactMapValues { UInt64($0.hasPrefix("0x") ? String($0.dropFirst(2)) : $0, radix: 16) } }
    }

    public struct TempGroup: Codable, Sendable {
        /// 整个键名匹配的正则
        public var pattern: String?
        /// 或者直接列出键名
        public var keys: [String]?
        /// 同组里以这个后缀结尾的键和以 z 结尾的键成对出现时，只取这个后缀的（M1 的 *z 叠了固定裕量）
        public var preferSuffix: String?
        /// 本组一个都读不到时退回这些键
        public var fallbackKeys: [String]?
        /// 本组一个都读不到时退回 HID 传感器（产品名前缀）
        public var hidProduct: String?

        public func matches(_ key: String) -> Bool {
            if let keys, keys.contains(key) { return true }
            if let pattern, let re = RegexCache.get(pattern) { return (try? re.wholeMatch(in: key)) != nil }
            return false
        }
    }

    /// 当前系统用得上的 CLPC 通道号
    public var clpcForThisOS: CLPC? {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        return clpc?.first { $0.osMajor == major }
    }

    /// 温度分组要读的 SMC 键（每个点读一次，不进每秒那一档）
    public func wantsTemperature(_ key: String) -> Bool {
        guard let temperature else { return false }
        return temperature.values.contains { $0.matches(key) || ($0.fallbackKeys ?? []).contains(key) }
    }

    /// 各个 SMC 键的标注（电源轨读数页上显示）。label 是短名，note 是鼠标悬停时的说明和证据。模块（blocks）里的键不用再写
    public var keyNotes: [String: KeyNote]?

    public struct KeyNote: Codable, Sendable {
        public var label: String
        public var note: String
    }

    public struct ACInputLoss: Codable, Sendable {
        public var freeBelowWatts: Double
        public var perWatt: Double
    }

    public struct Keys: Codable, Sendable {
        /// 整机功率，按顺序取第一个读得到的
        public var total: [String]
        /// 主电源轨：SoC、内存、SSD 都从它取电。整机 − 主轨 − USB 向外供电 = “其他”（主要是屏幕）
        public var main: String
        /// 适配器输入功率，大于 0.5 W 当作接着电源。没有就填 null
        public var acInput: String?
        /// 电池放电功率，小于 0.5 W 也当作接着电源。没有就填 null
        public var battery: String?
    }

    public struct Block: Codable, Sendable, Identifiable {
        public var id: String
        public var name: String
        /// 这个模块由哪几路电源轨供电，功率取它们的和
        public var keys: [String]
        /// 分解树里归到哪一组（如 "CPU"）。不填就直接挂在“有单独读数的部件”下面
        public var group: String?
        /// "measured"：读数和归属都确定；"inferred"：读数是实测，归属是按负载对出来的
        public var source: String
        /// 分摊到 App 时这一路按什么分：cpu_p / cpu_e / cpu_shared / gpu。不填就不分到 App
        public var role: Role?
        /// 归属是怎么对出来的，鼠标悬停时显示
        public var note: String?
    }

    public enum Role: String, Codable, Sendable, CaseIterable {
        case cpuP = "cpu_p", cpuE = "cpu_e", cpuShared = "cpu_shared", gpu
    }

    public struct Notes: Codable, Sendable {
        /// “主轨其余”（主轨 − 各路之和）里有什么
        public var rest: String
        /// “其他”（整机 − 主轨 − USB）里有什么
        public var off: String
        /// 整机读数的精度说明
        public var total: String
        /// 分解树上各格的简短副标题（可省，不写时用默认文案）
        public var mainSub: String?
        public var restSub: String?
        public var outsideSub: String?
        public var offSub: String?
    }

    public struct ScreenCalibration: Codable, Sendable {
        public var date: String
        /// 标定时整机用的是哪个键。和 keys.total 的第一个不一样时，曲线不能直接用
        public var totalKey: String
        /// [亮度 0–1, “其他”的功率 W]，亮度从小到大
        public var points: [[Double]]
        /// 关掉显示器（系统没睡）时“其他”的功率，W。可省
        public var screenOffWatts: Double?

        /// 亮度 b 时“其他”应该是多少瓦（分段线性）
        public func expected(brightness b: Double) -> Double? {
            guard let first = points.first, let last = points.last else { return nil }
            if b <= first[0] { return first[1] }
            for i in 1..<points.count where b <= points[i][0] {
                let (x0, y0, x1, y1) = (points[i - 1][0], points[i - 1][1], points[i][0], points[i][1])
                return y0 + (y1 - y0) * (b - x0) / (x1 - x0)
            }
            return last[1]
        }
    }

    public static let currentSchema = 1

    public var blockIDs: [String] { blocks.map(\.id) }
    public func isRail(_ key: String) -> Bool {
        guard !railExclude.contains(key), let re = RegexCache.get(railPattern) else { return false }
        return (try? re.wholeMatch(in: key)) != nil
    }

    /// 某个角色对应的那几路电源轨的 block 下标
    public func blockIndices(_ role: Role) -> [Int] { blocks.indices.filter { blocks[$0].role == role } }
    /// 采样时要读的键：几个总量，加上所有电源轨
    public func wants(_ key: String) -> Bool {
        keys.total.contains(key) || key == keys.main || key == keys.acInput || key == keys.battery || isRail(key)
    }
}

public enum ChipRegistry {
    /// 用户自己放的配置：不用重新编译 App 就能试一份新芯片的配置。同一个 id 时它盖过内置的
    public static var userDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SiLens/chips")
    }

    public static func loadAll() -> [ChipProfile] {
        var byID: [String: ChipProfile] = [:], order: [String] = []
        // 打包成 .app 以后配置在 Contents/Resources/chips；用 swift run、跑测试时在 SwiftPM 自己的资源包里
        let inApp = Bundle.main.resourceURL.map { $0.appendingPathComponent("chips") }
        let dir = inApp.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? Bundle.module.resourceURL!.appendingPathComponent("chips")
        let bundled = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
        let user = (try? FileManager.default.contentsOfDirectory(at: userDirectory, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "json" } ?? []
        for url in bundled + user {
            guard let data = try? Data(contentsOf: url), let p = try? JSONDecoder().decode(ChipProfile.self, from: data),
                  p.schema == ChipProfile.currentSchema else { continue }
            if byID[p.id] == nil { order.append(p.id) }
            byID[p.id] = p
        }
        return order.compactMap { byID[$0] }
    }

    public static func profile(for machine: Machine = .current) -> ChipProfile? {
        loadAll().first { $0.platforms.contains(machine.platform) }
    }
}

/// 正则编译一次就缓存：启动时要对上千个 SMC 键判断，运行中每个周期也要判断几十次
enum RegexCache {
    nonisolated(unsafe) private static var cache: [String: Regex<AnyRegexOutput>] = [:]
    private static let lock = NSLock()
    static func get(_ pattern: String) -> Regex<AnyRegexOutput>? {
        lock.withLock {
            if let r = cache[pattern] { return r }
            guard let r = try? Regex(pattern) else { return nil }
            cache[pattern] = r
            return r
        }
    }
}
