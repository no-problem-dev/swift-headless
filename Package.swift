// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "swift-store-inspector",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "StoreInspector", targets: ["StoreInspector"]),
    ],
    targets: [
        .target(name: "StoreInspector"),
        .testTarget(name: "StoreInspectorTests", dependencies: ["StoreInspector"]),
    ],
    swiftLanguageModes: [.v6]
)
