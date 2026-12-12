// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "YapperCore",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "YapperCore", targets: ["YapperCore"])],
    targets: [.target(name: "YapperCore"), .testTarget(name: "YapperCoreTests", dependencies: ["YapperCore"])]
)
