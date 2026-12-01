// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Macblox",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Macblox", targets: ["Macblox"]),
        .library(name: "MacbloxCore", targets: ["MacbloxCore"]),
    ],
    targets: [
        // Declarations for the private CGVirtualDisplay API, used by the frame rate limit remover.
        .target(name: "CVirtualDisplay"),
        .target(name: "MacbloxCore"),
        .executableTarget(
            name: "Macblox", dependencies: ["MacbloxCore", "CVirtualDisplay"],
            swiftSettings: [.enableUpcomingFeature("IsolatedDefaultValues")]),
        .testTarget(name: "MacbloxCoreTests", dependencies: ["MacbloxCore"]),
    ],
    swiftLanguageModes: [.v5]
)
