// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "trug",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "trug", path: "Sources/trug"),
        .testTarget(name: "TrugTests", dependencies: ["trug"], path: "Tests/TrugTests"),
    ],
    swiftLanguageModes: [.v5]
)
