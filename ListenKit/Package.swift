// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "ListenKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [.library(name: "ListenKit", targets: ["ListenKit"])],
    dependencies: [
        .package(url: "https://github.com/gradium-ai/xn-ptts.git", exact: "0.9.0"),
    ],
    targets: [
        .target(name: "ListenKit", dependencies: [.product(name: "ptts", package: "xn-ptts")]),
        .executableTarget(name: "listen-render", dependencies: ["ListenKit"]),
        .testTarget(name: "ListenKitTests", dependencies: ["ListenKit"], resources: [.copy("script-cases.json")]),
    ]
)
