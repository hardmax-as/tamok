// swift-tools-version: 6.2
// TamokProtocol: wire types shared by tamok-host and the apps. Nonisolated, Sendable value types.
import PackageDescription

#if os(Linux)
  let platformDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.2.0"),
  ]
  let targetDependencies: [Target.Dependency] = [
    .product(name: "Crypto", package: "swift-crypto"),
  ]
#else
  let platformDependencies: [Package.Dependency] = []
  let targetDependencies: [Target.Dependency] = []
#endif

let package = Package(
  name: "TamokProtocol",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "TamokProtocol", targets: ["TamokProtocol"]),
  ],
  dependencies: platformDependencies,
  targets: [
    .target(name: "TamokProtocol", dependencies: targetDependencies),
    .testTarget(
      name: "TamokProtocolTests",
      dependencies: ["TamokProtocol"] + targetDependencies,
      resources: [.copy("WireBenchCorpus")]
    ),
  ]
)
