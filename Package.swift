// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SiLens",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    targets: [
        // SMC 的调用结构体放在 C 里：它的内存布局必须和内核驱动一字节不差，Swift 里重写一遍出了错不会报
        .target(name: "CSMC", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        // 应用组账、IOReport、HID 温度：私有符号运行时 dlopen，结构体布局只在 C 里定义
        .target(name: "CSys", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        // 采集、分解、归因，不带界面。App 和命令行工具共用
        .target(name: "SiLensCore", dependencies: ["CSMC", "CSys"], resources: [.copy("Resources/chips")]),
        .executableTarget(name: "SiLens", dependencies: ["SiLensCore"]),
        // 适配新芯片用的命令行工具：列出电源轨、对比两段负载、标定屏幕
        .executableTarget(name: "siprobe", dependencies: ["SiLensCore"]),
        .testTarget(name: "SiLensCoreTests", dependencies: ["SiLensCore"]),
    ],
    swiftLanguageModes: [.v5]
)
