// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BulkheadCore",
    platforms: [.iOS(.v18), .macOS(.v15), .watchOS(.v11)],
    products: [
        .library(name: "BulkheadCore", targets: ["BulkheadCore"]),
        .library(name: "BulkheadSignals", targets: ["BulkheadSignals"])
    ],
    targets: [
        .target(name: "BulkheadCore"),
        .target(name: "BulkheadSignals"),
        .testTarget(name: "BulkheadSignalsTests", dependencies: ["BulkheadSignals"]),
        .testTarget(name: "BulkheadCoreTests", dependencies: ["BulkheadCore"])
    ]
)
