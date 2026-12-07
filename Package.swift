// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NativeTerm",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.5.1")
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
