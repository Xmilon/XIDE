// swift-tools-version: 6.0
// Compares GPUCompositor with SoftwareRasterizer; see main.swift.
import PackageDescription

let package = Package(
    name: "compare",
    dependencies: [.package(name: "swiftui", path: "../..")],
    targets: [
        .executableTarget(name: "compare", dependencies: [
            .product(name: "OVRender", package: "swiftui"), .product(name: "OVText", package: "swiftui"),
        ], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
