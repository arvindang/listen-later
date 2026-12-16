// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "ListenKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ListenKit", targets: ["ListenKit"]),
        .library(name: "ArticleImport", targets: ["ArticleImport"]),
    ],
    dependencies: [
        .package(url: "https://github.com/gradium-ai/xn-ptts.git", exact: "0.9.0"),
        .package(url: "https://github.com/lake-of-fire/swift-readability", revision: "d4f0824f5f4496791d01a83493ffccf3dd89c4cf"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.13.7"),
    ],
    targets: [
        .target(name: "ListenKit", dependencies: [.product(name: "ptts", package: "xn-ptts")]),
        .target(name: "ArticleImport", dependencies: [
            "ListenKit",
            .product(name: "SwiftReadability", package: "swift-readability"),
            .product(name: "SwiftSoup", package: "SwiftSoup"),
        ]),
        .executableTarget(name: "article-import", dependencies: ["ArticleImport"]),
        .executableTarget(name: "listen-render", dependencies: ["ListenKit"]),
        .testTarget(name: "ListenKitTests", dependencies: ["ListenKit", "ArticleImport"], resources: [.copy("script-cases.json")]),
    ]
)
