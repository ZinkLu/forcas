import Foundation

public enum AppVersion {
  public static var shortVersion: String {
    shortVersion(in: .main)
  }

  public static func shortVersion(in bundle: Bundle) -> String {
    (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
  }
}
