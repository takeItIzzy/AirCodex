// swift-tools-version: 6.2

import PackageDescription

let package = Package(
  name: "AirCodex",
  defaultLocalization: "zh-Hans",
  platforms: [
    .macOS(.v14)
  ],
  products: [
    .library(name: "AirCodexCore", targets: ["AirCodexCore"]),
    .executable(name: "AirCodex", targets: ["AirCodexApp"]),
  ],
  dependencies: [
    .package(
      url: "https://github.com/takeItIzzy/CodexCDPKit.git",
      .upToNextMinor(from: "0.1.0")
    )
  ],
  targets: [
    .target(
      name: "AirCodexCore",
      path: "Sources/AirCodexCore"
    ),
    .executableTarget(
      name: "AirCodexApp",
      dependencies: [
        "AirCodexCore",
        "Sparkle",
        .product(name: "CodexCDPKit", package: "CodexCDPKit"),
      ],
      path: "Sources/AirCodexApp",
      exclude: [
        "Resources/AirCodex.icns",
        "Resources/AirCodexIcon.png",
      ],
      resources: [
        .process("Resources/air75-v3-black-clean-plate.png")
      ],
      linkerSettings: [
        .linkedFramework("ApplicationServices"),
        .linkedFramework("CoreGraphics"),
        .linkedFramework("IOKit"),
        .linkedFramework("ServiceManagement"),
      ]
    ),
    .binaryTarget(
      name: "Sparkle",
      path: "Vendor/Sparkle.xcframework"
    ),
    .testTarget(
      name: "AirCodexCoreTests",
      dependencies: [
        "AirCodexCore",
        .product(name: "CodexCDPKit", package: "CodexCDPKit"),
      ],
      path: "Tests/AirCodexCoreTests"
    ),
  ],
  swiftLanguageModes: [.v6]
)
