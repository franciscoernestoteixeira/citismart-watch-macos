// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "CITSmartWatch",
    platforms: [.macOS(.v13)],
    products: [.library(name: "CITSmartCore", targets: ["CITSmartCore"]), .executable(name: "CITSmartMac", targets: ["CITSmartMac"])],
    targets: [
        .target(name: "CITSmartCore"),
        .executableTarget(name: "CITSmartMac", dependencies: ["CITSmartCore"]),
        .testTarget(name: "CITSmartCoreTests", dependencies: ["CITSmartCore"])
    ]
)
