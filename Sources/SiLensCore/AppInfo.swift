import AppKit
import CoreServices
import Darwin
import Foundation

/// 给界面上的每个 App、每个进程配一个“这是什么”：本地化名、图标、一句中英两份的说明。只在界面上用，不落盘。
///
/// App（bundle id）直接问系统要它的本地化名和图标；不属于任何 App 的进程先查内置的说明表（只收有把握的），
/// 查不到再按可执行文件所在的目录说明它大概属于哪一类。表从 mac-perf-dashboard 的 appinfo.py 搬过来再补了几条
@MainActor
public enum AppInfo {
    public struct Info {
        public var name: String
        public var what: LocalizedText?
        public var icon: NSImage?
        public var path: String?
        /// 下面几项只有悬停说明用：App Store 类别、版权方（App 自己写的，不翻译）、包标识、说明是从哪来的
        public var category: LocalizedText?
        public var vendor: String?
        public var bundleID: String?
        public var source: LocalizedText?
    }

    nonisolated static let srcBuiltin = L("内置说明", "Built-in description")
    nonisolated static let srcFolder = L("按所在目录判断", "Judged by its folder")
    nonisolated static let srcBundle = L("App 自己的包信息", "The app's own bundle info")

    static let system: [String: LocalizedText] = [
        "cfprefsd": L("偏好设置服务。所有 App 读写自己的设置（defaults / plist）都经过它，App 多的时候它会跟着忙", "Preferences service. Every app reads and writes its settings (defaults / plist) through it, so it gets busy when many apps are running"),
        "mds": L("Spotlight 的元数据服务器，负责维护全盘搜索索引", "Spotlight's metadata server, which maintains the search index for all disks"),
        "mds_stores": L("Spotlight 的索引存储进程，正在建索引或更新索引时占用高", "Spotlight's index store; busy while building or updating the index"),
        "mdworker_shared": L("Spotlight 的索引工人进程，逐个读文件内容来建搜索索引；刚拷入大量文件后会成群出现", "Spotlight indexing worker that reads file contents one by one to build the search index; shows up in swarms right after many files are copied in"),
        "mdworker": L("Spotlight 的索引工人进程，逐个读文件内容来建搜索索引", "Spotlight indexing worker that reads file contents one by one to build the search index"),
        "corespotlightd": L("Spotlight 的应用内容索引服务，索引邮件、备忘录、信息等 App 提供的内容", "Spotlight's app content indexer, covering content that apps like Mail, Notes and Messages provide"),
        "WindowServer": L("窗口服务器，把所有窗口合成到屏幕上。窗口多、外接显示器、动画多时占用高", "The window server, which composites every window onto the screen. Busy with many windows, external displays or lots of animation"),
        "kernel_task": L("内核本身。占用高通常是在做 I/O、内存压缩，或者机器过热时主动占用 CPU 来降温", "The kernel itself. High usage usually means I/O or memory compression, or the Mac deliberately occupying the CPU to cool down when it's too hot"),
        "launchd": L("1 号进程，负责启动和看护其他所有后台服务", "Process 1, which starts and looks after every other background service"),
        "loginwindow": L("登录窗口，管理用户会话；锁屏、登出、强制退出都由它处理", "The login window, which manages the user session; it handles lock screen, log out and Force Quit"),
        "trustd": L("证书信任评估服务，验证 HTTPS 证书和代码签名的证书链", "Certificate trust service, which checks HTTPS certificates and code-signing certificate chains"),
        "securityd": L("钥匙串和加密服务", "Keychain and cryptography service"),
        "secd": L("钥匙串同步服务（iCloud 钥匙串）", "Keychain sync service (iCloud Keychain)"),
        "accountsd": L("账户服务，替各 App 管理 iCloud、邮件等账户的登录状态", "Accounts service, which manages sign-in state for iCloud, mail and other accounts on behalf of apps"),
        "sharingd": L("隔空投送、接力、通用剪贴板这些“连续互通”功能的后台服务", "Background service for Continuity features: AirDrop, Handoff and Universal Clipboard"),
        "rapportd": L("和附近的 Apple 设备保持联络，供接力、隔空播放等功能使用", "Keeps in touch with nearby Apple devices for Handoff, AirPlay and similar features"),
        "remotepairingd": L("和 iPhone、iPad 等设备配对的服务（比如 Xcode 无线调试、iPhone 镜像）", "Pairs with devices like iPhone and iPad (for example Xcode wireless debugging, iPhone Mirroring)"),
        "fileproviderd": L("文件提供者服务，iCloud 云盘和各家网盘在访达里的同步都经过它", "File Provider service; iCloud Drive and other cloud drives sync in Finder through it"),
        "bird": L("iCloud 云盘的同步守护进程", "iCloud Drive sync daemon"),
        "cloudd": L("CloudKit 服务，替各 App 和 iCloud 同步数据", "CloudKit service, which syncs data with iCloud on behalf of apps"),
        "nsurlsessiond": L("后台下载服务，App 退出后仍在进行的下载和上传由它接手", "Background transfer service; it takes over downloads and uploads that continue after an app quits"),
        "UserEventAgent": L("系统事件代理，监听插拔设备、网络变化等事件并触发相应的后台任务", "System event agent, which listens for events like devices plugging in or network changes and triggers background tasks"),
        "universalaccessd": L("辅助功能服务（缩放、减弱动态效果、指针控制等）", "Accessibility service (Zoom, Reduce Motion, Pointer Control and so on)"),
        "distnoted": L("分布式通知服务，进程之间广播消息用", "Distributed notification service, used by processes to broadcast messages to each other"),
        "logd": L("统一日志服务，收集所有进程写的日志", "Unified logging service, which collects the logs every process writes"),
        "powerd": L("电源管理服务，决定何时睡眠、唤醒、降低功耗", "Power management service, which decides when to sleep, wake and save power"),
        "coreaudiod": L("核心音频服务，所有声音的输入输出都经过它", "Core Audio service; all sound input and output goes through it"),
        "bluetoothd": L("蓝牙服务", "Bluetooth service"),
        "airportd": L("Wi-Fi 服务，负责扫描和连接无线网络", "Wi-Fi service, which scans for and joins wireless networks"),
        "locationd": L("定位服务", "Location Services"),
        "mDNSResponder": L("域名解析和 Bonjour 局域网发现服务", "DNS resolution and Bonjour local network discovery service"),
        "configd": L("系统配置服务，维护网络设置等状态", "System configuration service, which keeps network settings and similar state"),
        "runningboardd": L("进程生命周期管理服务，决定各 App 何时可以运行、何时被挂起", "Process lifecycle service, which decides when each app may run and when it's suspended"),
        "lsd": L("Launch Services，记录哪种文件用哪个 App 打开", "Launch Services, which records which app opens which kind of file"),
        "tccd": L("隐私权限服务，摄像头、麦克风、文件访问等授权弹窗背后的进程", "Privacy permissions service, the process behind the camera, microphone and file access prompts"),
        "syspolicyd": L("系统安全策略服务，Gatekeeper 检查 App 来源和公证状态", "System security policy service; Gatekeeper checks of where an app came from and whether it's notarized"),
        "apsd": L("Apple 推送通知服务的长连接", "The long-lived connection for Apple Push Notification service"),
        "identityservicesd": L("iMessage 和 FaceTime 的账号与设备身份服务", "Account and device identity service for iMessage and FaceTime"),
        "imagent": L("信息 App 的后台代理，收发 iMessage", "Background agent of the Messages app, which sends and receives iMessages"),
        "softwareupdated": L("软件更新服务", "Software Update service"),
        "backupd": L("时间机器备份进程", "Time Machine backup process"),
        "fseventsd": L("文件系统事件服务，告诉其他进程哪些文件发生了变化", "File system events service, which tells other processes which files have changed"),
        "diskarbitrationd": L("磁盘仲裁服务，负责挂载和推出磁盘", "Disk Arbitration service, which mounts and ejects disks"),
        "contactsd": L("通讯录后台服务，同步联系人并为其他 App 提供联系人数据", "Contacts background service, which syncs contacts and provides contact data to other apps"),
        "suggestd": L("Siri 建议服务，从邮件、信息等内容里提取联系人和日程建议", "Siri Suggestions service, which picks contact and event suggestions out of mail, messages and other content"),
        "mediaanalysisd": L("照片和视频的内容分析服务（识别人物、场景、文字），通常在接电源且空闲时运行", "Content analysis for photos and videos (people, scenes, text); usually runs when on power and idle"),
        "photoanalysisd": L("照片 App 的人物与场景分析服务", "People and scene analysis for the Photos app"),
        "photolibraryd": L("照片图库的后台服务，负责图库数据库和 iCloud 照片同步", "Photos library background service, which manages the library database and iCloud Photos sync"),
        "chronod": L("桌面小组件的时间线刷新服务", "Timeline refresh service for desktop widgets"),
        "VTDecoderXPCService": L("系统的视频硬件解码服务，哪个 App 在播放视频就替它解码", "System hardware video decoding service; it decodes for whichever app is playing video"),
        "VTEncoderXPCService": L("系统的视频硬件编码服务，录屏、视频通话、导出视频时使用", "System hardware video encoding service, used for screen recording, video calls and exporting video"),
        "MTLCompilerService": L("Metal 着色器编译服务，App 第一次用到某个图形效果时替它编译", "Metal shader compiler service, which compiles a graphics effect the first time an app uses it"),
        "com.apple.WebKit.WebContent": L("WebKit 的网页内容进程。Safari 以及所有内嵌网页的 App（邮件、帮助窗口等）每个页面一个", "WebKit web content process. Safari and every app that embeds web pages (Mail, help windows and so on) get one per page"),
        "com.apple.WebKit.GPU": L("WebKit 的图形进程，替网页做绘制和视频播放", "WebKit graphics process, which draws pages and plays video for them"),
        "com.apple.WebKit.Networking": L("WebKit 的网络进程，替网页发起所有网络请求", "WebKit networking process, which makes every network request for web pages"),
        "com.apple.appkit.xpc.openAndSavePanelService": L("“打开”和“存储”对话框的独立进程，出于沙盒隔离，文件选择窗口不在 App 自己的进程里", "Separate process for the Open and Save dialogs; for sandboxing, the file picker doesn't run inside the app's own process"),
        "WindowManager": L("台前调度和窗口平铺的管理进程", "Manages Stage Manager and window tiling"),
        "ControlCenter": L("菜单栏右侧的控制中心", "Control Center on the right of the menu bar"),
        "Dock": L("程序坞，同时负责调度中心和启动台", "The Dock, which also handles Mission Control and Launchpad"),
        "Finder": L("访达，文件管理器和桌面", "Finder, the file manager and desktop"),
        "SystemUIServer": L("菜单栏上的系统状态图标", "System status icons in the menu bar"),
        "NotificationCenter": L("通知中心和桌面小组件的界面", "The Notification Center and desktop widgets interface"),
        "UniversalControl": L("通用控制，用同一套键盘鼠标跨设备操作 Mac 和 iPad", "Universal Control, which uses one keyboard and mouse across a Mac and an iPad"),
        "WiFiAgent": L("菜单栏上的 Wi-Fi 图标和菜单", "The Wi-Fi icon and menu in the menu bar"),
        "node": L("Node.js 运行时。它是被别的程序启动的，具体在跑什么要看启动它的是谁", "Node.js runtime. Another program started it; what it's running depends on who started it"),
        "claude": L("Claude Code，Anthropic 的命令行编程助手。它启动的 shell、git、node 等子进程也都算在这一行里", "Claude Code, Anthropic's command-line coding assistant. The shell, git, node and other child processes it starts are counted in this row too"),
        "esbuild": L("JavaScript 打包工具 esbuild，通常由前端开发服务器启动", "The esbuild JavaScript bundler, usually started by a front-end dev server"),
        "siriactionsd": L("Siri 和“快捷指令”的后台服务，运行自动化和快捷指令", "Background service for Siri and Shortcuts; runs automations and shortcuts"),
        "MenuBarAgent": L("菜单栏的系统代理进程", "System agent process for the menu bar"),
        "WallpaperAgent": L("桌面墙纸（包括动态墙纸）的绘制进程", "Draws the desktop wallpaper, including dynamic wallpapers"),
        "CursorUIViewService": L("输入光标旁的提示界面（输入法、听写等）", "The hint UI next to the text cursor (input methods, dictation and so on)"),
        "TextInputMenuAgent": L("菜单栏上的输入法菜单", "The input-method menu in the menu bar"),
        "AutoFill": L("系统的自动填充服务（密码、验证码）", "The system AutoFill service (passwords, verification codes)"),
        "SafariPlatformSupport.Helper": L("Safari 平台支持的辅助进程，替系统的自动填充、密码等功能工作；曾在 M5 上观察到它卡住后持续占 GPU", "Helper for Safari platform support, working for system AutoFill, passwords and similar features; on M5 it has been seen stuck and holding the GPU"),
        "ScreenTimeAgent": L("屏幕使用时间的统计代理", "Usage-statistics agent for Screen Time"),
        "knowledge-agent": L("系统的使用习惯学习服务，给 Siri 建议、聚焦等用", "Learns usage habits for Siri Suggestions, Spotlight and similar features"),
        "duetexpertd": L("系统的使用预测服务，预测你接下来要用哪个 App、联系谁", "Usage prediction service that guesses which app you'll open or whom you'll contact next"),
    ]

    static let dirHints: [(String, LocalizedText)] = [
        ("/System/Applications/", L("macOS 自带的 App", "App that comes with macOS")),
        ("/System/Library/CoreServices/", L("macOS 核心服务，随系统自带", "macOS core service, comes with the system")),
        ("/System/Library/PrivateFrameworks/", L("macOS 私有框架里的辅助进程，随系统自带", "Helper process in a private macOS framework, comes with the system")),
        ("/System/Library/Frameworks/", L("macOS 系统框架里的辅助进程，随系统自带", "Helper process in a macOS system framework, comes with the system")),
        ("/System/", L("macOS 系统组件，随系统自带", "macOS system component, comes with the system")),
        ("/usr/libexec/", L("macOS 后台守护进程，随系统自带", "macOS background daemon, comes with the system")),
        ("/usr/sbin/", L("macOS 系统管理程序，随系统自带", "macOS system administration program, comes with the system")),
        ("/usr/bin/", L("macOS 自带的命令行工具", "Command-line tool that comes with macOS")),
        ("/Library/Input Methods/", L("第三方输入法", "Third-party input method")),
        ("/Library/Apple/", L("Apple 提供的系统附加组件", "System add-on provided by Apple")),
        ("/opt/homebrew/", L("通过 Homebrew 安装的程序", "Program installed with Homebrew")),
        ("/Library/", L("安装在系统级目录的第三方组件", "Third-party component installed in a system-wide folder")),
    ]

    private static var cache: [String: Info] = [:]

    /// key 是 AppKey.id，fallbackName 是记录里存的显示名
    public static func info(key: String, fallbackName: String) -> Info {
        // 文字字段都是 LocalizedText，切语言不用重查
        let ck = key
        if let i = cache[ck] { return i }
        var info = Info(name: fallbackName, what: nil, icon: nil, path: nil, category: nil, vendor: nil, bundleID: nil, source: nil)
        if key == AppKey.windowServer.id {
            info.what = system["WindowServer"]
        } else if !key.hasPrefix("bin:") && !key.hasPrefix("sys:") {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
                info.path = url.path
                info.icon = NSWorkspace.shared.icon(forFile: url.path)
                info.bundleID = key
                let bundle = Bundle(url: url)
                if let b = bundle {
                    let n = (b.localizedInfoDictionary?["CFBundleDisplayName"] ?? b.infoDictionary?["CFBundleDisplayName"] ?? b.localizedInfoDictionary?["CFBundleName"]) as? String
                    if let n, !n.isEmpty { info.name = n }
                    info.bundleID = b.bundleIdentifier ?? key
                }
                // 和看板 appinfo.py 的 mdls 读同一组 Spotlight 属性，只是不起子进程
                let md = spotlight(url)
                info.category = Self.category(name: md.category, type: md.categoryType)
                info.vendor = md.copyright ?? (bundle?.infoDictionary?["NSHumanReadableCopyright"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let base = (url.path as NSString).lastPathComponent.replacingOccurrences(of: ".app", with: "")
                if let w = system[base] {
                    info.what = w; info.source = srcBuiltin
                } else if let h = dirHints.first(where: { url.path.hasPrefix($0.0) && $0.0 != "/Library/" }) {
                    // .app 在 /Library/ 下多半就是普通第三方 App，“系统级目录的第三方组件”反而误导，交给下面按包信息说
                    info.what = h.1; info.source = srcFolder
                } else {
                    info.what = info.category.map { L($0.zh + "类应用", $0.en + " app") } ?? L("应用程序", "Application")
                    info.source = srcBundle
                }
            } else {
                // 系统的辅助程序常常是包 id 但不在“应用程序”里，按 id 的最后一段查说明表
                let last = String(key.split(separator: ".").last ?? "")
                info.what = system[key] ?? system[last]
                if info.what != nil { info.source = srcBuiltin }
                if !key.hasPrefix("cid:") { info.bundleID = key }  // cid:<n> 是认不出的应用组临时行，不是包标识
            }
        } else {
            let exe = String(key.drop(while: { $0 != ":" }).dropFirst())
            info.what = system[exe]
            if info.what != nil { info.source = srcBuiltin }
            if info.what == nil, let path = findPath(exe: exe) {
                info.path = path
                info.what = dirHints.first { path.hasPrefix($0.0) }?.1
                if info.what != nil { info.source = srcFolder }
            }
        }
        if key == AppKey.windowServer.id { info.source = srcBuiltin }
        cache[ck] = info
        return info
    }

    /// 读 App 包的 Spotlight 属性（mdls 看到的那几项）。读不到（没建索引、索引关了）就都是 nil
    nonisolated static func spotlight(_ url: URL) -> (category: String?, categoryType: String?, copyright: String?) {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return (nil, nil, nil) }
        let get = { (k: CFString) -> String? in
            (MDItemCopyAttribute(item, k) as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        return (get("kMDItemAppStoreCategory" as CFString), get("kMDItemAppStoreCategoryType" as CFString), get(kMDItemCopyright))
    }

    /// 类别的中英两份。中文用 Spotlight 给的本地化名（系统语言是中文时就是“效率”这样的词）；
    /// 英文按类别标识推（public.app-category.developer-tools → Developer tools），和看板一样，不随系统语言变
    nonisolated static func category(name: String?, type: String?) -> LocalizedText? {
        let en = type.map { $0.split(separator: ".").last.map(String.init) ?? $0 }
            .map { $0.replacingOccurrences(of: "-", with: " ") }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
        switch (name, en) {
        case let (n?, e?): return L(n, e)
        case let (n?, nil): return L(n, n)
        case let (nil, e?): return L(e, e)
        default: return nil
        }
    }

    /// 悬停说明的文字，和看板 index.html 的 showTip 同一套规则：
    /// 第二行写它是哪一类（系统账户 / 用户可见 / 当前用户后台），不是系统账户且多于 1 个进程时注明合并显示；没有值的字段不写。
    /// 位置里的家目录换成 ~，免得截图带出用户名
    nonisolated public static func card(name: String, klass: Kind, procName: String?, nproc: Int,
                                        what: LocalizedText?, category: LocalizedText?, vendor: String?, bundleID: String?,
                                        path: String?, source: LocalizedText?, home: String = NSHomeDirectory()) -> LocalizedText {
        func build(_ en: Bool) -> String {
            let t = { (zh: String, e: String) in en ? e : zh }
            var tp = klass == .system ? t("系统账户进程", "System account process")
                : klass == .visible ? t("用户可见 App", "App you can see") : t("当前用户后台进程", "Background process of the current user")
            if let p = procName, p != name { tp += t(" · 进程名 ", " · process name ") + p }
            if klass != .system && nproc > 1 { tp += t(" · \(nproc) 个进程合并显示", " · \(nproc) processes shown together") }
            var lines = [name, tp, "", what?.pick(english: en) ?? t("还没有查到说明", "No description found")]
            let loc = path.map { !home.isEmpty && ($0 == home || $0.hasPrefix(home + "/")) ? "~" + $0.dropFirst(home.count) : $0 }
            let rows: [(String, String?)] = [
                (t("类别", "Category"), category?.pick(english: en)), (t("版权方", "Copyright"), vendor), (t("包标识", "Bundle ID"), bundleID),
                (t("位置", "Location"), loc), (t("说明来源", "Description from"), source?.pick(english: en)),
            ]
            let kept = rows.compactMap { r in r.1.map { r.0 + t("：", ": ") + $0 } }
            if !kept.isEmpty { lines.append(""); lines += kept }
            return lines.joined(separator: "\n")
        }
        return LocalizedText(build(false), build(true))
    }

    public enum Kind: Sendable { case system, visible, background }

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
