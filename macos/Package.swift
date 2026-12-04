// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Ply",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ply", targets: ["Ply"])],
    targets: [
        .target(name: "PlyKit"),
        .target(name: "PlyUI", dependencies: ["PlyKit"]),
        .executableTarget(name: "Ply", dependencies: ["PlyUI"]),
        .testTarget(name: "PlyKitTests", dependencies: ["PlyKit"]),
    ],
    swiftLanguageModes: [.v5]
)
