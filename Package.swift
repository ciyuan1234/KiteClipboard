// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "KiteClipboard",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "KiteClipboard"),
        .testTarget(name: "KiteClipboardTests", dependencies: ["KiteClipboard"])
    ]
)
