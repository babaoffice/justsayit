// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "JSICore",
  platforms: [.macOS(.v14), .iOS(.v17)],
  products: [
    .library(name: "JSICore", targets: ["JSICore"]),
  ],
  targets: [
    .target(
      name: "JSICore",
      resources: [
        .copy("Resources/prompts"),
        .copy("Resources/models.json"),
      ]
    ),
    .testTarget(
      name: "JSICoreTests",
      dependencies: ["JSICore"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
  ]
)
