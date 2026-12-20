// swift-tools-version: 6.2
// TamokHost: session discovery, adapters, status model, API and push for one host.
// `tamok-host` is the executable that runs it.
// No default MainActor isolation here: the host is a server, shared state lives in actors.
import PackageDescription

#if os(Linux)
  let linuxDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.2.0"),
  ]
  let linuxTargetDependencies: [Target.Dependency] = [
    .product(name: "Crypto", package: "swift-crypto"),
  ]
#else
  let linuxDependencies: [Package.Dependency] = []
  let linuxTargetDependencies: [Target.Dependency] = []
#endif

let package = Package(
  name: "TamokHost",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "TamokHost", targets: ["TamokHost"]),
    .executable(name: "tamok-host", targets: ["tamok-host"]),
  ],
  dependencies: [
    .package(path: "../protocol"),
    // Approved in docs/STACK.md ("Host HTTP/WebSocket server: Hummingbird 2"). Pinned exactly.
    .package(url: "https://github.com/hummingbird-project/hummingbird.git", exact: "2.29.0"),
    .package(url: "https://github.com/hummingbird-project/hummingbird-websocket.git", exact: "2.8.1"),
  ] + linuxDependencies,
  targets: [
    .target(
      name: "TamokHost",
      dependencies: [
        .product(name: "TamokProtocol", package: "protocol"),
        .product(name: "Hummingbird", package: "hummingbird"),
        .product(name: "HummingbirdWebSocket", package: "hummingbird-websocket"),
      ] + linuxTargetDependencies
    ),
    .executableTarget(name: "tamok-host", dependencies: ["TamokHost"]),
    .testTarget(
      name: "TamokHostTests",
      dependencies: [
        "TamokHost",
        .product(name: "TamokProtocol", package: "protocol"),
      ] + linuxTargetDependencies,
      exclude: ["Fixtures"]
    ),
  ]
)
