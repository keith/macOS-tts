// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SpeakText",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "SpeakText",
            path: "Sources/SpeakText"
        ),
    ]
)
