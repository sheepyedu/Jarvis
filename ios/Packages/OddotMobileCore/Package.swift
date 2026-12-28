// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OddotMobileCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "OddotMobileCore", targets: ["OddotMobileCore"])],
    targets: [
        .target(name: "OddotMobileCore"),
        .testTarget(name: "OddotMobileCoreTests", dependencies: ["OddotMobileCore"]),
    ]
)
