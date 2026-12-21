import Foundation

public enum AppVersion {
  public static var shortVersion: String {
    shortVersion(in: .main)
  }

  public static func shortVersion(in bundle: Bundle) -> String {
    (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
  }

  public static var buildNumber: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
  }

  public static var displayString: String {
    "v\(shortVersion)"
  }
}
