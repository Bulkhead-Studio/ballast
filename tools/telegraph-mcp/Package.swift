// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TelegraphMCP",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TelegraphMCPCore", targets: ["TelegraphMCPCore"]),
        .executable(name: "telegraph-mcp", targets: ["telegraph-mcp"])
    ],
    dependencies: [
        .package(path: "../../packages/BulkheadCore"),
        .package(path: "../../packages/BulkheadHealth")
    ],
    targets: [
        .target(
            name: "TelegraphMCPCore",
            dependencies: [
                .product(name: "BulkheadCore", package: "BulkheadCore"),
                .product(name: "BulkheadHealth", package: "BulkheadHealth")
            ]
        ),
        .executableTarget(
            name: "telegraph-mcp",
            dependencies: ["TelegraphMCPCore"]
        ),
        .testTarget(
            name: "TelegraphMCPTests",
            dependencies: [
                "TelegraphMCPCore",
                .product(name: "BulkheadSignals", package: "BulkheadCore"),
                .product(name: "BulkheadHealth", package: "BulkheadHealth")
            ]
        )
    ]
)
