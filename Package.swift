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
        .executable(name: "WeChatForAgent", targets: ["WeChatForAgentApp"])
    ],
    targets: [
        .target(
            name: "WeChatForAgentCore",
            path: "Sources/WeChatForAgentCore"
        ),
        .target(
            name: "WeChatCaptureEngine",
            dependencies: ["WeChatForAgentCore"],
            path: "Sources/WeChatCaptureEngine",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision")
            ]
        ),
        .executableTarget(
            name: "WeChatForAgentApp",
            dependencies: ["WeChatForAgentCore", "WeChatCaptureEngine"],
            path: "Sources/WeChatForAgentApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .testTarget(
            name: "WeChatForAgentCoreTests",
            dependencies: ["WeChatForAgentCore", "WeChatCaptureEngine"],
            path: "Tests/WeChatForAgentCoreTests"
        )
    ]
)
