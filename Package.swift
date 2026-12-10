// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClipStrip",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ClipStripCore", targets: ["ClipStripCore"]),
        .executable(name: "ClipStrip", targets: ["ClipStripApp"])
    ],
    targets: [
        .target(
            name: "ClipStripCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("Network"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "ClipStripApp",
            dependencies: ["ClipStripCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(
            name: "ClipStripCoreTests",
            dependencies: ["ClipStripCore"]
        )
    ]
)
