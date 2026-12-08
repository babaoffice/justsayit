import Foundation

/// Where JSICore's prompts and models.json live. In the shipped app the SwiftPM resource bundle sits in
/// Contents/Resources (codesign refuses it at the .app root, where `Bundle.module` looks), so check there first.
enum JSIResources {
  static let bundle: Bundle = {
    if let url = Bundle.main.resourceURL?.appendingPathComponent("JSICore_JSICore.bundle"),
       let b = Bundle(url: url) { return b }
    return Bundle.module
  }()
}
