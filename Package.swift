// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Klatka",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "KlatkaCore", path: "Sources/KlatkaCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "klatka", dependencies: ["KlatkaCore"], path: "Sources/klatka"),
        .executableTarget(name: "KlatkaApp", dependencies: ["KlatkaCore"], path: "Sources/KlatkaApp"),
    ],
    swiftLanguageModes: [.v5]
)
