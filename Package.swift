// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "copista",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "copista", path: "Sources/copista"),
        .testTarget(name: "CopistaTests", dependencies: ["copista"], path: "Tests/CopistaTests"),
    ],
    swiftLanguageModes: [.v5]
)
