// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "PowerSplit",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    targets: [
        // SMC 的调用结构体放在 C 里：它的内存布局必须和内核驱动一字节不差，Swift 里重写一遍出了错不会报
        .target(name: "CSMC", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        // 采集、分解、归因，不带界面。App 和命令行工具共用
        .target(name: "PowerSplitCore", dependencies: ["CSMC"], resources: [.copy("Resources/chips")]),
        .executableTarget(name: "PowerSplit", dependencies: ["PowerSplitCore"]),
        // 适配新芯片用的命令行工具：列出电源轨、对比两段负载、标定屏幕
        .executableTarget(name: "psprobe", dependencies: ["PowerSplitCore"]),
        .testTarget(name: "PowerSplitCoreTests", dependencies: ["PowerSplitCore"]),
    ],
    swiftLanguageModes: [.v5]
)
