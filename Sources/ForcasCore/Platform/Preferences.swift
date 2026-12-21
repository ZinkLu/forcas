import Foundation

@MainActor
public protocol PreferencesStoring: AnyObject {
  func stringArray(forKey key: String) -> [String]?
  func bool(forKey key: String) -> Bool
  func save(_ values: [String], key: String)
  func save(_ value: Bool, key: String)
}

extension UserDefaults: PreferencesStoring {
  public func save(_ values: [String], key: String) { set(values, forKey: key) }
  public func save(_ value: Bool, key: String) { set(value, forKey: key) }
}
