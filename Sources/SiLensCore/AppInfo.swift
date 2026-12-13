import AppKit
import Darwin
import Foundation

/// 给界面上的每个 App、每个进程配一个“这是什么”：本地化名、图标、一句中文说明。只在界面上用，不落盘。
///
/// App（bundle id）直接问系统要它的本地化名和图标；不属于任何 App 的进程先查内置的说明表（只收有把握的），
/// 查不到再按可执行文件所在的目录说明它大概属于哪一类。表从 mac-perf-dashboard 的 appinfo.py 搬过来再补了几条
@MainActor
public enum AppInfo {
    public struct Info {
        public var name: String
        public var what: String?
        public var icon: NSImage?
        public var path: String?
    }

    static let system: [String: String] = [
        "cfprefsd": "偏好设置服务。所有 App 读写自己的设置（defaults / plist）都经过它，App 多的时候它会跟着忙",
        "mds": "Spotlight 的元数据服务器，负责维护全盘搜索索引",
        "mds_stores": "Spotlight 的索引存储进程，正在建索引或更新索引时占用高",
        "mdworker_shared": "Spotlight 的索引工人进程，逐个读文件内容来建搜索索引；刚拷入大量文件后会成群出现",
        "mdworker": "Spotlight 的索引工人进程，逐个读文件内容来建搜索索引",
        "corespotlightd": "Spotlight 的应用内容索引服务，索引邮件、备忘录、信息等 App 提供的内容",
        "WindowServer": "窗口服务器，把所有窗口合成到屏幕上。窗口多、外接显示器、动画多时占用高",
        "kernel_task": "内核本身。占用高通常是在做 I/O、内存压缩，或者机器过热时主动占用 CPU 来降温",
        "launchd": "1 号进程，负责启动和看护其他所有后台服务",
        "loginwindow": "登录窗口，管理用户会话；锁屏、登出、强制退出都由它处理",
        "trustd": "证书信任评估服务，验证 HTTPS 证书和代码签名的证书链",
        "securityd": "钥匙串和加密服务",
        "secd": "钥匙串同步服务（iCloud 钥匙串）",
        "accountsd": "账户服务，替各 App 管理 iCloud、邮件等账户的登录状态",
        "sharingd": "隔空投送、接力、通用剪贴板这些“连续互通”功能的后台服务",
        "rapportd": "和附近的 Apple 设备保持联络，供接力、隔空播放等功能使用",
        "remotepairingd": "和 iPhone、iPad 等设备配对的服务（比如 Xcode 无线调试、iPhone 镜像）",
        "fileproviderd": "文件提供者服务，iCloud 云盘和各家网盘在访达里的同步都经过它",
        "bird": "iCloud 云盘的同步守护进程",
        "cloudd": "CloudKit 服务，替各 App 和 iCloud 同步数据",
        "nsurlsessiond": "后台下载服务，App 退出后仍在进行的下载和上传由它接手",
        "UserEventAgent": "系统事件代理，监听插拔设备、网络变化等事件并触发相应的后台任务",
        "universalaccessd": "辅助功能服务（缩放、减弱动态效果、指针控制等）",
        "distnoted": "分布式通知服务，进程之间广播消息用",
        "logd": "统一日志服务，收集所有进程写的日志",
        "powerd": "电源管理服务，决定何时睡眠、唤醒、降低功耗",
        "coreaudiod": "核心音频服务，所有声音的输入输出都经过它",
        "bluetoothd": "蓝牙服务",
        "airportd": "Wi-Fi 服务，负责扫描和连接无线网络",
        "locationd": "定位服务",
        "mDNSResponder": "域名解析和 Bonjour 局域网发现服务",
        "configd": "系统配置服务，维护网络设置等状态",
        "runningboardd": "进程生命周期管理服务，决定各 App 何时可以运行、何时被挂起",
        "lsd": "Launch Services，记录哪种文件用哪个 App 打开",
        "tccd": "隐私权限服务，摄像头、麦克风、文件访问等授权弹窗背后的进程",
        "syspolicyd": "系统安全策略服务，Gatekeeper 检查 App 来源和公证状态",
        "apsd": "Apple 推送通知服务的长连接",
        "identityservicesd": "iMessage 和 FaceTime 的账号与设备身份服务",
        "imagent": "信息 App 的后台代理，收发 iMessage",
        "softwareupdated": "软件更新服务",
        "backupd": "时间机器备份进程",
        "fseventsd": "文件系统事件服务，告诉其他进程哪些文件发生了变化",
        "diskarbitrationd": "磁盘仲裁服务，负责挂载和推出磁盘",
        "contactsd": "通讯录后台服务，同步联系人并为其他 App 提供联系人数据",
        "suggestd": "Siri 建议服务，从邮件、信息等内容里提取联系人和日程建议",
        "mediaanalysisd": "照片和视频的内容分析服务（识别人物、场景、文字），通常在接电源且空闲时运行",
        "photoanalysisd": "照片 App 的人物与场景分析服务",
        "photolibraryd": "照片图库的后台服务，负责图库数据库和 iCloud 照片同步",
        "chronod": "桌面小组件的时间线刷新服务",
        "VTDecoderXPCService": "系统的视频硬件解码服务，哪个 App 在播放视频就替它解码",
        "VTEncoderXPCService": "系统的视频硬件编码服务，录屏、视频通话、导出视频时使用",
        "MTLCompilerService": "Metal 着色器编译服务，App 第一次用到某个图形效果时替它编译",
        "com.apple.WebKit.WebContent": "WebKit 的网页内容进程。Safari 以及所有内嵌网页的 App（邮件、帮助窗口等）每个页面一个",
        "com.apple.WebKit.GPU": "WebKit 的图形进程，替网页做绘制和视频播放",
        "com.apple.WebKit.Networking": "WebKit 的网络进程，替网页发起所有网络请求",
        "com.apple.appkit.xpc.openAndSavePanelService": "“打开”和“存储”对话框的独立进程，出于沙盒隔离，文件选择窗口不在 App 自己的进程里",
        "WindowManager": "台前调度和窗口平铺的管理进程",
        "ControlCenter": "菜单栏右侧的控制中心",
        "Dock": "程序坞，同时负责调度中心和启动台",
        "Finder": "访达，文件管理器和桌面",
        "SystemUIServer": "菜单栏上的系统状态图标",
        "NotificationCenter": "通知中心和桌面小组件的界面",
        "UniversalControl": "通用控制，用同一套键盘鼠标跨设备操作 Mac 和 iPad",
        "WiFiAgent": "菜单栏上的 Wi-Fi 图标和菜单",
        "node": "Node.js 运行时。它是被别的程序启动的，具体在跑什么要看启动它的是谁",
        "claude": "Claude Code，Anthropic 的命令行编程助手。它启动的 shell、git、node 等子进程也都算在这一行里",
        "esbuild": "JavaScript 打包工具 esbuild，通常由前端开发服务器启动",
        "siriactionsd": "Siri 和“快捷指令”的后台服务，运行自动化和快捷指令",
        "MenuBarAgent": "菜单栏的系统代理进程",
        "WallpaperAgent": "桌面墙纸（包括动态墙纸）的绘制进程",
        "CursorUIViewService": "输入光标旁的提示界面（输入法、听写等）",
        "TextInputMenuAgent": "菜单栏上的输入法菜单",
        "AutoFill": "系统的自动填充服务（密码、验证码）",
        "SafariPlatformSupport.Helper": "Safari 平台支持的辅助进程，替系统的自动填充、密码等功能工作；曾在 M5 上观察到它卡住后持续占 GPU",
        "ScreenTimeAgent": "屏幕使用时间的统计代理",
        "knowledge-agent": "系统的使用习惯学习服务，给 Siri 建议、聚焦等用",
        "duetexpertd": "系统的使用预测服务，预测你接下来要用哪个 App、联系谁",
    ]

    static let dirHints: [(String, String)] = [
        ("/System/Applications/", "macOS 自带的 App"),
        ("/System/Library/CoreServices/", "macOS 核心服务，随系统自带"),
        ("/System/Library/PrivateFrameworks/", "macOS 私有框架里的辅助进程，随系统自带"),
        ("/System/Library/Frameworks/", "macOS 系统框架里的辅助进程，随系统自带"),
        ("/System/", "macOS 系统组件，随系统自带"),
        ("/usr/libexec/", "macOS 后台守护进程，随系统自带"),
        ("/usr/sbin/", "macOS 系统管理程序，随系统自带"),
        ("/usr/bin/", "macOS 自带的命令行工具"),
        ("/Library/Input Methods/", "第三方输入法"),
        ("/Library/Apple/", "Apple 提供的系统附加组件"),
        ("/opt/homebrew/", "通过 Homebrew 安装的程序"),
        ("/Library/", "安装在系统级目录的第三方组件"),
    ]

    private static var cache: [String: Info] = [:]

    /// key 是 AppKey.id，fallbackName 是记录里存的显示名
    public static func info(key: String, fallbackName: String) -> Info {
        if let i = cache[key] { return i }
        var info = Info(name: fallbackName, what: nil, icon: nil, path: nil)
        if key == AppKey.windowServer.id {
            info.what = system["WindowServer"]
        } else if !key.hasPrefix("bin:") && !key.hasPrefix("sys:") {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
                info.path = url.path
                info.icon = NSWorkspace.shared.icon(forFile: url.path)
                if let b = Bundle(url: url) {
                    let n = (b.localizedInfoDictionary?["CFBundleDisplayName"] ?? b.infoDictionary?["CFBundleDisplayName"] ?? b.localizedInfoDictionary?["CFBundleName"]) as? String
                    if let n, !n.isEmpty { info.name = n }
                }
                if url.path.hasPrefix("/System/") { info.what = system[(url.path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")] ?? "macOS 自带的程序" }
            } else {
                // 系统的辅助程序常常是包 id 但不在“应用程序”里，按 id 的最后一段查说明表
                let last = String(key.split(separator: ".").last ?? "")
                info.what = system[key] ?? system[last]
            }
        } else {
            let exe = String(key.drop(while: { $0 != ":" }).dropFirst())
            info.what = system[exe]
            if info.what == nil, let path = findPath(exe: exe) {
                info.path = path
                info.what = dirHints.first { path.hasPrefix($0.0) }?.1
            }
        }
        cache[key] = info
        return info
    }

    /// 在当前进程里找一个可执行文件名对应的路径（进程已经退出就找不到）
    private static func findPath(exe: String) -> String? {
        var pids = [Int32](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        for pid in pids.prefix(max(0, n)) where pid > 0 {
            let p = IdentityResolver.path(pid)
            if (p as NSString).lastPathComponent == exe { return p }
        }
        return nil
    }
}
