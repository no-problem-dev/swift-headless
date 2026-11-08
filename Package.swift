// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "swift-headless",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "Headless", targets: ["Headless"]),
    ],
    targets: [
        .target(name: "Headless"),
        .testTarget(name: "HeadlessTests", dependencies: ["Headless"]),
    ],
    swiftLanguageModes: [.v6]
)
