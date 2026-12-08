import Foundation

/// Where JSICore's prompts and models.json live. In the shipped app the SwiftPM resource bundle sits in
/// Contents/Resources (codesign refuses it at the .app root, where `Bundle.module` looks), so check there first.
///
/// Release builds never touch `Bundle.module`: SwiftPM's generated accessor embeds the absolute build path
/// (`/Users/<name>/...`), which would end up inside the shipped binary. Debug builds (and `swift test`) may use it.
enum JSIResources {
  static let bundleName = "JSICore_JSICore.bundle"

  /// Nil when the resource bundle is missing; callers then throw their own "missing resource" error.
  static let bundle: Bundle? = {
    // 1. the app: JustSayIt.app/Contents/Resources/
    if let url = Bundle.main.resourceURL?.appendingPathComponent(bundleName), let b = Bundle(url: url) { return b }
    // 2. beside the executable: `swift run` and `.build/release/JustSayIt --selftest`
    if let url = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        .appendingPathComponent(bundleName), let b = Bundle(url: url) { return b }
    #if DEBUG
    return Bundle.module
    #else
    return nil
    #endif
  }()
}
