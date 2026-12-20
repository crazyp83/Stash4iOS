// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StashFraming",
    platforms: [
        .iOS(.v15),
        .macOS(.v12)
    ],
    products: [],
    targets: [
        .target(
            name: "StashFraming",
            path: "StashApp",
            sources: ["StashHTTPFraming.swift", "StashGraphQL.swift"]
        ),
        .testTarget(
            name: "StashHTTPFramingTests",
            dependencies: ["StashFraming"],
            path: "Tests"
        )
    ]
)
