// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MobileE2E",
    platforms: [.macOS("26.0")],
    dependencies: [.package(path: "../ios/Packages/JarvisMobileCore")],
    targets: [
        // run-all.sh stages an isolated, byte-checked copy of the desktop sources.
        .target(name: "DeskTwin", path: "NativeSources",
                swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-enable-testing", "-driver-batch-count", "2"])]),
        .executableTarget(name: "MobileE2E", dependencies: [
            "DeskTwin", .product(name: "JarvisMobileCore", package: "JarvisMobileCore")
        ], swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
