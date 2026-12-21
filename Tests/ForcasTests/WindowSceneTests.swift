import AppKit
import ForcasChatUI
import OrcaProtocol
import ScreenCaptureKit
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

/// Opt-in WindowServer captures of our own panels only. Uses fictional, disconnected test data.
@MainActor
final class WindowSceneTests: XCTestCase {
  func testWindowScenes() async throws {
    guard let path = ProcessInfo.processInfo.environment["FORCAS_WINDOW_RENDER_DIR"], path.hasPrefix("/")
    else { return }
    let output = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let filter = ProcessInfo.processInfo.environment["FORCAS_WINDOW_SCENES"]?.split(separator: ",").map(
      String.init)
    for scheme in [ColorScheme.light, .dark] {
      for name in [
        "main", "minimal-bot-hover", "approvals", "terminal", "project-add", "bot-add", "subscriptions",
        "ports", "bot-workers", "bot-sessions", "minimal-files", "terminal-empty",
        "unfocused", "high-contrast", "solid", "high-contrast-solid", "create-bot", "files", "notch-states",
        "notch-sticky-chat"
      ] {
        guard filter?.contains(name) ?? true else { continue }
        let prefix = name.hasPrefix("notch-") ? name : "window-" + name
        let url = output.appendingPathComponent(prefix + (scheme == .dark ? "-dark" : "-light") + "@2x.png")
        if name == "notch-states" {
          let content = try await islandStates()
          try await capture(
            content, scheme: scheme, name: name, size: CGSize(width: 864, height: 332), url: url)
        } else if name == "notch-sticky-chat" {
          let content = try await sticky()
          try await capture(
            content, scheme: scheme, name: name, size: CGSize(width: 864, height: 424), url: url)
        } else {
          let ui = try await window(name)
          if name.hasPrefix("terminal") {
            let grid = try grid(noMatch: name == "terminal-empty")
            try await capture(
              CompanionFrame(ui: ui) { grid }, scheme: scheme, name: name, size: ui.companion.size, url: url)
          } else {
            let content = try conversation(name)
            try await capture(
              CompanionFrame(ui: ui) { content }, scheme: scheme, name: name, size: ui.companion.size,
              url: url)
          }
        }
      }
    }
  }

  private func capture(_ view: some View, scheme: ColorScheme, name: String, size: CGSize, url: URL)
    async throws
  {
    _ = NSApplication.shared
    let dark = scheme == .dark
    let contrast = name.hasPrefix("high-contrast")
    let appearance: NSAppearance.Name =
      contrast
      ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
      : (dark ? .darkAqua : .aqua)
    let bounds = CGRect(origin: .zero, size: size)
    let root = view.frame(width: size.width, height: size.height)
      .environment(\.allowsRuntimeRequests, false)
      .environment(\.agentChoices, ["claude", "codex", "opencode"])
      .environment(\.glassTier, name.hasSuffix("solid") ? .solid : .supported)
      // NSAppearance alone does not set SwiftUI's read-only colorSchemeContrast on test panels.
      .environment(\._colorSchemeContrast, contrast ? .increased : .standard)
      .environment(\.pauseActivityAnimation, true)
      .environment(\.locale, Locale(identifier: "en_US"))
      .environment(\.displayScale, 2)
      .environment(\.controlActiveState, name == "unfocused" ? .inactive : .key)
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let panel = NSPanel(
      contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.hasShadow = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.level = .normal
    panel.appearance = NSAppearance(named: appearance)
    panel.center()
    panel.contentView = host
    host.frame = bounds
    let backdrop = NSWindow(
      contentRect: panel.frame.insetBy(dx: -32, dy: -32), styleMask: .borderless, backing: .buffered,
      defer: false)
    backdrop.isReleasedWhenClosed = false
    backdrop.ignoresMouseEvents = true
    backdrop.backgroundColor =
      dark
      ? NSColor(srgbRed: 0.12, green: 0.15, blue: 0.19, alpha: 1)
      : NSColor(srgbRed: 0.90, green: 0.93, blue: 0.97, alpha: 1)
    backdrop.orderBack(nil)
    panel.order(.above, relativeTo: backdrop.windowNumber)
    defer {
      panel.orderOut(nil)
      panel.contentView = nil
      panel.close()
      backdrop.close()
    }
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(620))
    host.layoutSubtreeIfNeeded()
    OffscreenTests.checkScrollers(in: host, scene: name)
    let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
    let window = try XCTUnwrap(content.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
    let filter = SCContentFilter(desktopIndependentWindow: window)
    let config = SCStreamConfiguration()
    config.width = Int(size.width * 2)
    config.height = Int(size.height * 2)
    config.showsCursor = false
    config.ignoreShadowsSingleWindow = true
    config.shouldBeOpaque = false
    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    XCTAssertEqual(image.width, config.width)
    XCTAssertEqual(image.height, config.height)
    let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    try data.write(to: url, options: .atomic)
  }
}
