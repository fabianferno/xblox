// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "xblox",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "xblox", targets: ["xblox"])
    ],
    targets: [
        .executableTarget(name: "xblox")
    ]
)
