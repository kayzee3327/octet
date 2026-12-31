// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Octet",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Octet", targets: ["Octet"])],
    targets: [
        .target(name: "OctetCore"),
        .executableTarget(name: "Octet", dependencies: ["OctetCore"]),
        .testTarget(name: "OctetCoreTests", dependencies: ["OctetCore"])
    ]
)
