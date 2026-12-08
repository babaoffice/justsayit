// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "JustSayIt",
  platforms: [.macOS(.v14)],
  targets: [
    .executableTarget(name: "JustSayIt"),
  ],
  swiftLanguageModes: [.v5]
)
