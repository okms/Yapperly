// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "YapperCore",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.executable(name: "yapperly", targets: ["yapperly"]), .library(name: "YapperCore", targets: ["YapperCore"])],
    targets: [.target(name: "YapperCore"), .executableTarget(name: "yapperly", dependencies: ["YapperCore"]), .testTarget(name: "YapperCoreTests", dependencies: ["YapperCore"])]
)
