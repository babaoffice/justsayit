// swift-tools-version:6.0
import PackageDescription

// Run tools/fetch-vendor.sh once before building: it unpacks sherpa-onnx, whisper.cpp and llama.cpp into Vendor/.
let vendor = Context.packageDirectory + "/Vendor"

let package = Package(
  name: "JustSayIt",
  platforms: [.macOS(.v14)],
  dependencies: [
    .package(path: "Packages/JSICore"),
    // In-app updates. Pinned to one exact release (Package.resolved pins its revision too); build-app.sh embeds
    // Sparkle.framework in Contents/Frameworks and signs it inside-out.
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
  ],
  targets: [
    // sherpa-onnx (Silero VAD + SenseVoice): C API header + static libraries.
    .target(name: "CSherpaOnnx"),
    // whisper.cpp and llama.cpp: dynamic frameworks, each with its own copy of ggml (kept apart on purpose).
    .binaryTarget(name: "whisper", path: "Vendor/whisper/build-apple/whisper.xcframework"),
    .binaryTarget(name: "llama", path: "Vendor/llama/build-apple/llama.xcframework"),
    .target(
      name: "JSIEngine",
      dependencies: [
        "CSherpaOnnx", "whisper", "llama",
        .product(name: "JSICore", package: "JSICore"),
      ],
      linkerSettings: [
        .unsafeFlags([
          "-L\(vendor)/sherpa-onnx/lib",
          "-lsherpa-onnx-c-api", "-lsherpa-onnx-core", "-lonnxruntime",
          "-lkaldi-native-fbank-core", "-lkaldi-decoder-core", "-lkaldi-native-io-core", "-lkaldi-hmm-gmm-core",
          "-lsherpa-onnx-fstfar", "-lsherpa-onnx-fst", "-lsherpa-onnx-kaldifst-core",
          "-lkissfft-float", "-lssentencepiece_core", "-lutf8proc",
        ]),
        .linkedLibrary("c++"),
        .linkedFramework("Accelerate"),
        .linkedFramework("Foundation"),
        .linkedFramework("CoreML"),
      ]
    ),
    .executableTarget(
      name: "JustSayIt",
      dependencies: [
        "JSIEngine",
        .product(name: "JSICore", package: "JSICore"),
        .product(name: "Sparkle", package: "Sparkle"),
      ],
      linkerSettings: [
        // In JustSayIt.app the two frameworks live in Contents/Frameworks (the bare build finds them beside the binary).
        .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
      ]
    ),
  ],
  swiftLanguageModes: [.v5]
)
