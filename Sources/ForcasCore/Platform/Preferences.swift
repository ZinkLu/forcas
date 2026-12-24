import Foundation

@MainActor
public protocol PreferencesStoring: AnyObject {
  func stringArray(forKey key: String) -> [String]?
  func bool(forKey key: String) -> Bool
  func double(forKey key: String) -> Double?
  func save(_ values: [String], key: String)
  func save(_ value: Bool, key: String)
  func save(_ value: Double, key: String)
}

public extension PreferencesStoring {
  func double(forKey key: String) -> Double? {
    stringArray(forKey: key)?.first.flatMap(Double.init)
  }

  func save(_ value: Double, key: String) {
    save([String(value)], key: key)
  }
}

extension UserDefaults: PreferencesStoring {
  public func double(forKey key: String) -> Double? {
    (object(forKey: key) as? NSNumber)?.doubleValue
  }

  public func save(_ values: [String], key: String) { set(values, forKey: key) }
  public func save(_ value: Bool, key: String) { set(value, forKey: key) }
  public func save(_ value: Double, key: String) { set(value, forKey: key) }
}
