// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JarvisMobileCore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "JarvisMobileCore", targets: ["JarvisMobileCore"])],
    targets: [
        .target(name: "JarvisMobileCore"),
        .testTarget(name: "JarvisMobileCoreTests", dependencies: ["JarvisMobileCore"]),
    ]
)
