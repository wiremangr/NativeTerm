// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NativeTerm",
    platforms: [.macOS(.v13)],
    dependencies: [
        // Bootstrapped by scripts/package_app.sh from a pinned SwiftTerm revision.
        .package(path: ".deps/SwiftTerm")
    ],
    targets: [
        .executableTarget(
            name: "NativeTerm",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/NativeTerm"
        )
    ]
)
