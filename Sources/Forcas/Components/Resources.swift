import Foundation

enum AppResources {
  static var resourceRoots: [URL] {
    let primary = Bundle.main.bundleIdentifier == "ai.forcas.app" ? Bundle.main : Bundle.module
    return [primary.resourceURL, Bundle.main.resourceURL].compactMap { $0 }
  }

  static func url(_ name: String, extension suffix: String, folder: String = "Assets") -> URL? {
    // Packaged apps copy the two asset directories into Contents/Resources. A missing
    // avatar must fall through to its symbol without initializing SwiftPM's debug bundle.
    let source = Bundle.main.bundleIdentifier == "ai.forcas.app" ? Bundle.main : Bundle.module
    return source.url(forResource: name, withExtension: suffix, subdirectory: folder)
  }
}
