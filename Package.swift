// swift-tools-version: 6.2
import PackageDescription

let strict: [SwiftSetting] = [.swiftLanguageMode(.v6)]
let relaxed: [SwiftSetting] = [.swiftLanguageMode(.v5)]

let package = Package(
    name: "simrex",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "simrex", targets: ["simrex"]),
        .library(name: "SimRexKit", targets: [
            "SimRexCore", "SimRexLifecycle", "SimRexServices", "SimRexAutomation", "SimRexApps", "SimRexDisplay", "SimRexHost",
            "SimRexRex", "SimRexPane", "SimRexMCP", "SimHostKit",
        ]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(url: "https://github.com/grpc/grpc-swift-2.git", exact: "2.4.3"),
        .package(url: "https://github.com/grpc/grpc-swift-nio-transport.git", exact: "2.9.2"),
        .package(url: "https://github.com/grpc/grpc-swift-protobuf.git", exact: "2.4.1"),
    ],
    targets: [
        .target(name: "SimRexCore", swiftSettings: strict),
        .target(name: "SimRexLifecycle", dependencies: ["SimRexCore"], swiftSettings: strict),
        .target(name: "SimRexServices", dependencies: ["SimRexCore"], swiftSettings: strict),
        .target(
            name: "IdbProto",
            dependencies: [
                .product(name: "GRPCCore", package: "grpc-swift-2"),
                .product(name: "GRPCProtobuf", package: "grpc-swift-protobuf"),
            ],
            swiftSettings: relaxed
        ),
        .target(
            name: "SimRexAutomation",
            dependencies: [
                "SimRexCore", "IdbProto",
                .product(name: "GRPCCore", package: "grpc-swift-2"),
                .product(name: "GRPCNIOTransportHTTP2", package: "grpc-swift-nio-transport"),
                .product(name: "GRPCProtobuf", package: "grpc-swift-protobuf"),
            ],
            swiftSettings: relaxed
        ),
        .target(name: "SimRexApps", dependencies: ["SimRexCore"], swiftSettings: strict),
        .target(name: "CSimHost", linkerSettings: [.linkedFramework("Foundation")]),
        .target(
            name: "SimHostKit",
            dependencies: ["CSimHost"],
            swiftSettings: [
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .target(name: "SimRexDisplay", dependencies: ["SimRexCore", "SimHostKit", "CSimHost"], swiftSettings: relaxed),
        .target(name: "SimRexHost", dependencies: ["SimRexCore"], swiftSettings: strict),
        .target(name: "SimRexRex", dependencies: ["SimRexCore"], swiftSettings: strict),
        .target(name: "SimRexPane", dependencies: ["SimRexCore", "SimRexHost", "SimRexDisplay", "SimRexRex"], swiftSettings: relaxed),
        .target(name: "SimRexMCP", dependencies: ["SimRexCore"], swiftSettings: strict),
        .executableTarget(
            name: "simrex",
            dependencies: [
                "SimRexCore", "SimRexLifecycle", "SimRexServices", "SimRexAutomation", "SimRexApps", "SimRexDisplay", "SimRexHost",
                "SimRexRex", "SimRexPane", "SimRexMCP",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: relaxed
        ),
        .testTarget(
            name: "SimRexTests",
            dependencies: ["simrex", "SimRexCore", "SimRexLifecycle", "SimRexServices", "SimRexApps", "SimRexAutomation", "SimRexDisplay", "SimRexHost", "SimRexMCP", "SimRexRex", "SimRexPane"],
            swiftSettings: relaxed
        ),
    ]
)
