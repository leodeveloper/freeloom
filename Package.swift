// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FreeLoom",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "FreeLoom", targets: ["FreeLoom"])
    ],
    targets: [
        .target(
            name: "FreeLoomCore",
            path: "Sources/FreeLoomCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .executableTarget(
            name: "FreeLoom",
            dependencies: ["FreeLoomCore"],
            path: "Sources/FreeLoomApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "FreeLoomTestRunner",
            dependencies: ["FreeLoomCore"],
            path: "Tests/FreeLoomTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
