// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "OverheadCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "OverheadCore", targets: ["OverheadCore"])],
    dependencies: [
        // Must match the flatc version that generated SolarXR_generated.swift.
        .package(url: "https://github.com/google/flatbuffers.git", exact: "25.2.10")
    ],
    targets: [
        .target(name: "OverheadCore", dependencies: [.product(name: "FlatBuffers", package: "flatbuffers")]),
        .testTarget(name: "OverheadCoreTests", dependencies: ["OverheadCore"])
    ]
)
