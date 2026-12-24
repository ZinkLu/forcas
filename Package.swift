// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Forcas",
  platforms: [
    .macOS(.v14)
  ],
  products: [
    .library(name: "OrcaProtocol", targets: ["OrcaProtocol"]),
    .library(name: "ForcasCore", targets: ["ForcasCore"]),
    .library(name: "ForcasChatUI", targets: ["ForcasChatUI"]),
    .executable(name: "Forcas", targets: ["Forcas"])
  ],
  targets: [
    // Official static VT engine. No terminal views, PTY process or third-party Swift packages.
    .binaryTarget(
      name: "GhosttyVt",
      url: "https://release.files.ghostty.org/libghostty-vt/1.1.0/ghostty-vt-1.1.0.xcframework.zip",
      checksum: "b5f38b438b152a9814ecb17b97b8303e61a56533613034f4486af4395def236a"
    ),
    .target(
      name: "OrcaProtocol",
      path: "Sources/OrcaProtocol",
      swiftSettings: [
        .enableUpcomingFeature("ExistentialAny")
      ]
    ),
    .target(
      name: "ForcasCore",
      dependencies: ["OrcaProtocol", "GhosttyVt"],
      path: "Sources/ForcasCore",
      swiftSettings: [
        .enableUpcomingFeature("ExistentialAny")
      ]
    ),
    .target(
      name: "ForcasChatUI", dependencies: ["OrcaProtocol"],
      exclude: ["ORCA_PROTOCOL_MANIFEST.md"],
      resources: [.copy("Resources/Render"), .copy("Resources/Canvas")],
      swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
    ),
    .executableTarget(
      name: "Forcas", dependencies: ["ForcasCore", "OrcaProtocol", "ForcasChatUI"],
      resources: [.copy("Resources/Assets"), .copy("Resources/Editor")],
      swiftSettings: [.enableUpcomingFeature("ExistentialAny")]
    ),
    .testTarget(
      name: "ForcasChatUITests", dependencies: ["ForcasChatUI", "OrcaProtocol"]
    ),
    .testTarget(
      name: "ForcasTests", dependencies: ["Forcas", "ForcasChatUI", "ForcasCore", "OrcaProtocol"]
    ),
    .testTarget(
      name: "OrcaProtocolTests",
      dependencies: ["OrcaProtocol"],
      path: "Tests/OrcaProtocolTests"
    ),
    .testTarget(
      name: "ForcasCoreTests",
      dependencies: ["OrcaProtocol", "ForcasCore"],
      path: "Tests/ForcasCoreTests"
    ),
    .testTarget(
      name: "ForcasPerformanceTests",
      dependencies: ["OrcaProtocol", "ForcasCore", "ForcasChatUI", "Forcas"],
      path: "Tests/ForcasPerformanceTests"
    )
  ]
)
