// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "WithPin",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "WithPin", targets: ["WithPin"])],
    targets: [
        .target(name: "WithPinCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "WithPin", dependencies: ["WithPinCore"]),
        .testTarget(name: "WithPinCoreTests", dependencies: ["WithPinCore"])
    ]
)
