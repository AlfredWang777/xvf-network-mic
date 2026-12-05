// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "XVFNetworkMic",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "XVFNetworkBridgeCore", targets: ["XVFNetworkBridgeCore"]),
        .library(name: "XVFNetworkClientKit", targets: ["XVFNetworkClientKit"]),
        .executable(name: "XVFNetworkBridge", targets: ["XVFNetworkBridge"]),
        .executable(name: "XVFNetworkMic", targets: ["XVFNetworkMicApp"]),
    ],
    dependencies: [
        .package(path: "Packages/XVFProtocols"),
    ],
    targets: [
        .target(
            name: "CXVFAudioRing",
            publicHeadersPath: "include"
        ),
        .target(
            name: "XVFNetworkBridgeCore",
            dependencies: [
                "CXVFAudioRing",
                .product(
                    name: "XVFCanonicalProtocol",
                    package: "XVFProtocols"
                ),
            ]
        ),
        .target(
            name: "XVFNetworkClientKit",
            dependencies: [
                "CXVFAudioRing",
                "XVFNetworkBridgeCore",
                .product(
                    name: "XVFCanonicalProtocol",
                    package: "XVFProtocols"
                ),
            ]
        ),
        .executableTarget(
            name: "XVFNetworkBridge",
            dependencies: ["XVFNetworkBridgeCore", "XVFNetworkClientKit"]
        ),
        .executableTarget(
            name: "XVFNetworkMicApp",
            dependencies: [
                "XVFNetworkBridgeCore",
                "XVFNetworkClientKit",
                .product(
                    name: "XVFCanonicalProtocol",
                    package: "XVFProtocols"
                ),
            ]
        ),
        .testTarget(
            name: "XVFNetworkBridgeCoreTests",
            dependencies: ["XVFNetworkBridgeCore"]
        ),
        .testTarget(
            name: "XVFNetworkClientKitTests",
            dependencies: ["XVFNetworkBridgeCore", "XVFNetworkClientKit"]
        ),
        .testTarget(
            name: "XVFNetworkMicAppTests",
            dependencies: ["XVFNetworkMicApp"]
        ),
    ]
)
