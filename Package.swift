// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StashProxyFraming",
    platforms: [
        .iOS(.v15),
        .macOS(.v12)
    ],
    products: [],
    targets: [
        .target(
            name: "StashFraming",
            path: "StashApp",
            sources: ["StashHTTPFraming.swift"]
        ),
        .testTarget(
            name: "StashHTTPFramingTests",
            dependencies: ["StashFraming"],
            path: "Tests"
        )
    ]
)
