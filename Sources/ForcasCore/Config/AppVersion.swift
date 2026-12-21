import Foundation

public enum AppVersion {
  public static var shortVersion: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0-dev"
  }

  public static var buildNumber: String {
    (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "0"
  }

  public static var displayString: String {
    "v\(shortVersion)"
  }
}
