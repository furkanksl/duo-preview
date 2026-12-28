// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DuoPreview",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "DuoPreview", targets: ["DuoPreview"]),
        .executable(name: "duo", targets: ["duo"]),
    ],
    targets: [
        .target(name: "DuoIPC"),
        .executableTarget(name: "DuoPreview", dependencies: ["DuoIPC"]),
        .executableTarget(name: "duo", dependencies: ["DuoIPC"]),
        .testTarget(name: "DuoIPCTests", dependencies: ["DuoIPC"]),
        .testTarget(name: "DuoPreviewTests", dependencies: ["DuoPreview"]),
    ],
    swiftLanguageModes: [.v5]
)
