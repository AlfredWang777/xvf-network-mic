// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "XVFProtocols",
    products: [.library(name: "XVFCanonicalProtocol", targets: ["XVFCanonicalProtocol"])],
    targets: [
        .target(name: "XVFCanonicalProtocol"),
        .testTarget(name: "XVFCanonicalProtocolTests", dependencies: ["XVFCanonicalProtocol"]),
    ]
)
