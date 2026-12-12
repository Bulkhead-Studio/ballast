// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BallastMCP",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [
        .library(name: "BallastMCPCore", targets: ["BallastMCPCore"]),
        .executable(name: "ballast-mcp", targets: ["ballast-mcp"])
    ],
    dependencies: [
        .package(path: "../../packages/BulkheadCore"),
        .package(path: "../../packages/BulkheadHealth")
    ],
    targets: [
        .target(
            name: "BallastMCPCore",
            dependencies: [
                .product(name: "BulkheadCore", package: "BulkheadCore"),
                .product(name: "BulkheadHealth", package: "BulkheadHealth")
            ]
        ),
        .executableTarget(
            name: "ballast-mcp",
            dependencies: ["BallastMCPCore"]
        ),
        .testTarget(
            name: "BallastMCPTests",
            dependencies: [
                "BallastMCPCore",
                .product(name: "BulkheadSignals", package: "BulkheadCore"),
                .product(name: "BulkheadHealth", package: "BulkheadHealth")
            ]
        )
    ]
)
