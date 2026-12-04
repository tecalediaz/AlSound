// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AlSound",
    // SwiftPM solo procesa los directorios .lproj si hay defaultLocalization.
    defaultLocalization: "es",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AudioRouterCore", targets: ["AudioRouterCore"]),
        .executable(name: "AlSoundTool", targets: ["AlSoundTool"]),
        .executable(name: "AlSound", targets: ["AlSound"]),
    ],
    targets: [
        .target(name: "AudioRouterCore"),
        .executableTarget(
            name: "AlSoundTool",
            dependencies: ["AudioRouterCore"],
            // La herramienta de línea de comandos no tiene bundle .app, pero el permiso de TCC del process tap necesita ver
            // la descripción de uso del Info.plist, así que el plist se embebe directamente en el segmento __TEXT del Mach-O.
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-sectcreate",
                    "-Xlinker", "__TEXT",
                    "-Xlinker", "__info_plist",
                    "-Xlinker", "Packaging/CLIInfo.plist",
                ])
            ]
        ),
        .executableTarget(
            name: "AlSound",
            dependencies: ["AudioRouterCore"],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "AudioRouterCoreTests",
            dependencies: ["AudioRouterCore"]
        ),
    ]
)
