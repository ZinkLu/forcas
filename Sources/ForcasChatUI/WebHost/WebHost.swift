import AppKit
import Foundation
import WebKit

/// Shared configuration and resource-bundle lookup for all `WKWebView` hosts across Forcas.
public enum WebHost {
  public static let appBundleIdentifier = "ai.forcas.app"

  public static var isPackagedApp: Bool {
    Bundle.main.bundleIdentifier == appBundleIdentifier
  }

  /// Returns `Bundle.main` inside a packaged `.app` bundle without evaluating SwiftPM's `Bundle.module`,
  /// and falls back to the caller's module bundle in debug and test runs.
  public static func resourceBundle(module: @autoclosure () -> Bundle) -> Bundle {
    isPackagedApp ? .main : module()
  }

  /// Returns the ordered resource bundles to search for packaged `.app` vs SwiftPM debug/test runs.
  public static func resourceBundles(module: @autoclosure () -> Bundle) -> [Bundle] {
    isPackagedApp ? [.main] : [module(), .main]
  }

  /// Opt-in flag to expose the offscreen visual renderer to Safari Web Inspector in DEBUG builds.
  public static var inspectsOffscreenInDebug: Bool {
    #if DEBUG
      return ProcessInfo.processInfo.environment["FORCAS_DEV_INSPECT_OFFSCREEN"] == "1"
    #else
      return false
    #endif
  }

  @MainActor
  public static func makeConfiguration(
    dataStore: WKWebsiteDataStore = .nonPersistent(),
    requiresUserActionForMedia: Bool = false
  ) -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = dataStore
    configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
    if requiresUserActionForMedia {
      configuration.mediaTypesRequiringUserActionForPlayback = .all
    }
    return configuration
  }

  @MainActor
  public static func configure(
    _ webView: WKWebView,
    allowsMagnification: Bool = false,
    allowsLinkPreview: Bool = false,
    clearFocusRing: Bool = true,
    inspectableInDebug: Bool = true
  ) {
    if clearFocusRing {
      webView.focusRingType = .none
    }
    webView.allowsLinkPreview = allowsLinkPreview
    webView.allowsMagnification = allowsMagnification
    #if DEBUG
      webView.isInspectable = inspectableInDebug
    #else
      webView.isInspectable = false
    #endif
  }
}
