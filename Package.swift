// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "gcoco",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "gcoco", targets: ["gcoco"]),
        .executable(name: "GcocoApp", targets: ["GcocoApp"]),
    ],
    targets: [
        .target(name: "GcocoCore"),
        .executableTarget(name: "gcoco", dependencies: ["GcocoCore"]),
        .executableTarget(name: "GcocoApp", dependencies: ["GcocoCore"]),
        // XCTest / Swift Testing are unavailable without a full Xcode install,
        // so tests live in a plain executable: `swift run gcoco-selftest`.
        .executableTarget(name: "gcoco-selftest", dependencies: ["GcocoCore"]),
    ]
)
