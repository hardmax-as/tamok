// swift-tools-version: 6.2
// TamokClient: the app-side connection to a tamok-host and the observable models the UI reads.
import PackageDescription

let package = Package(
  name: "TamokClient",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "TamokClient", targets: ["TamokClient"]),
  ],
  dependencies: [
    .package(path: "../protocol"),
  ],
  targets: [
    .target(
      name: "TamokClient",
      dependencies: [.product(name: "TamokProtocol", package: "protocol")],
      resources: [.process("AgentMarks"), .process("Announcements/Media")],
      swiftSettings: [.defaultIsolation(MainActor.self)]
    ),
    .testTarget(
      name: "TamokClientTests",
      dependencies: ["TamokClient"],
      exclude: ["Fixtures"],
      swiftSettings: [.defaultIsolation(MainActor.self)]
    ),
  ]
)
