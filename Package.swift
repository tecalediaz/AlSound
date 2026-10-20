// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AlSound",
    // 有了 defaultLocalization，SwiftPM 才會處理 .lproj 目錄。
    defaultLocalization: "es",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AudioRouterCore", targets: ["AudioRouterCore"]),
        .executable(name: "AlSoundTool", targets: ["AlSoundTool"]),
        .executable(name: "AlSound", targets: ["AlSound"]),
    ],
    targets: [
        .target(
            name: "AudioRouterCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "AlSoundTool",
            dependencies: ["AudioRouterCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            // 命令列工具沒有 .app bundle，但 process tap 的 TCC 授權需要看到
            // Info.plist 裡的用途說明，所以直接把 plist 嵌進 Mach-O 的 __TEXT 段。
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-sectcreate",
                "-Xlinker", "__TEXT",
                "-Xlinker", "__info_plist",
                "-Xlinker", "Packaging/CLIInfo.plist",
            ])]
        ),
        .executableTarget(
            name: "AlSound",
            dependencies: ["AudioRouterCore"],
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "AudioRouterCoreTests",
            dependencies: ["AudioRouterCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
