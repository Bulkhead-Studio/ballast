// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BulkheadHealth",
    platforms: [.iOS(.v18), .macOS(.v15), .watchOS(.v11)],
    products: [
        .library(name: "BulkheadHealth", targets: ["BulkheadHealth"])
    ],
    dependencies: [
        .package(path: "../BulkheadCore")
    ],
    targets: [
        .target(name: "BulkheadHealth", dependencies: [
            .product(name: "BulkheadCore", package: "BulkheadCore"),
            .product(name: "BulkheadSignals", package: "BulkheadCore")
        ]),
        .testTarget(name: "BulkheadHealthTests", dependencies: ["BulkheadHealth", .product(name: "BulkheadSignals", package: "BulkheadCore")])
    ]
)
