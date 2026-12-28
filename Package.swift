// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WeChatForAgent",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "WeChatForAgentCore", targets: ["WeChatForAgentCore"]),
        .library(name: "WeChatCaptureEngine", targets: ["WeChatCaptureEngine"]),
        .library(name: "WeChatShareKit", targets: ["WeChatShareKit"]),
        .executable(name: "WeChatForAgent", targets: ["WeChatForAgentApp"]),
        .executable(name: "wechat-ctx", targets: ["WeChatContextCLI"]),
        .executable(name: "WeChatForAgentShare", targets: ["WeChatForAgentShare"])
    ],
    targets: [
        // App-Extension-safe IPC contract shared by the sandboxed Share Extension (.appex)
        // and the unsandboxed host app. Must only use APIs available to app extensions.
        .target(
            name: "WeChatShareKit",
            path: "Sources/WeChatShareKit",
            swiftSettings: [
                .unsafeFlags(["-application-extension"])
            ]
        ),
        .target(
            name: "WeChatForAgentCore",
            path: "Sources/WeChatForAgentCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z")
            ]
        ),
        .target(
            name: "WeChatCaptureEngine",
            dependencies: ["WeChatForAgentCore", "WeChatShareKit"],
            path: "Sources/WeChatCaptureEngine",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Security"),
                .linkedFramework("Vision")
            ]
        ),
        .executableTarget(
            name: "WeChatForAgentApp",
            dependencies: ["WeChatForAgentCore", "WeChatCaptureEngine", "WeChatShareKit"],
            path: "Sources/WeChatForAgentApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "WeChatContextCLI",
            dependencies: ["WeChatForAgentCore"],
            path: "Sources/WeChatContextCLI"
        ),
        // macOS Share Extension binary. Packaged by scripts/build_app.sh into
        // Contents/PlugIns/<Appex>.appex (one binary, several per-action Info.plists).
        // Entry point is Foundation's _NSExtensionMain, not Swift's main.
        .executableTarget(
            name: "WeChatForAgentShare",
            dependencies: ["WeChatShareKit"],
            path: "Sources/WeChatForAgentShare",
            swiftSettings: [
                .unsafeFlags(["-application-extension"])
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("UniformTypeIdentifiers"),
                .unsafeFlags([
                    "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
                    "-Xlinker", "-application_extension"
                ])
            ]
        ),
        .testTarget(
            name: "WeChatForAgentCoreTests",
            dependencies: ["WeChatForAgentCore", "WeChatCaptureEngine", "WeChatShareKit"],
            path: "Tests/WeChatForAgentCoreTests"
        )
    ]
)
