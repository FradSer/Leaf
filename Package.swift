// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Leaf",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/2389-research/MermaidKit.git", exact: "2.13.0")
    ],
    targets: [
        .executableTarget(name: "Leaf", dependencies: [
            .product(name: "MermaidRender", package: "MermaidKit"),
            .product(name: "MermaidLayout", package: "MermaidKit")
        ], path: "Sources"),
        .testTarget(name: "LeafTests", dependencies: ["Leaf"], path: "Tests")
    ]
)
