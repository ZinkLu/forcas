import Foundation
import os

// Offline, immutable WebKit resources bundled under Resources/Render/.
// Regeneration and SHA-256 verification rules are documented in ORCA_PROTOCOL_MANIFEST.md.
// Never resolve a script from a chat message, the workspace, a CDN, or a user-installed library.
enum ChatRenderScripts {
  static let katexUpstreamSHA256 = "608ba65190845e9a9b6865ec75cd5d04fa9bc1ef86a6d23e6b01340d5f55eee3"
  static let mermaidUpstreamSHA256 = "581ed7d74bd9048d0e3a91363927d72ef22942d7722546b27f7cc29e35390eb8"
  static let katexBundledSHA256 = "ab6676a5d6233d0cf955321a2d0d16c5f16d0c97656925e83e9cfc0477441ca4"
  static let mermaidBundledSHA256 = "83a6ba0259ccc4a19725489897f92f733a455dfb83a72baf63e1efcafc75b41e"

  private struct Cache {
    var katex: String?
    var mermaid: String?
    var mermaidHost: String?
    var warming = false
  }
  private static let cache = OSAllocatedUnfairLock(initialState: Cache())

  /// Packaged `.app` bundles copy `Render/` into `Contents/Resources/Render`;
  /// SwiftPM debug and test runs resolve via `Bundle.module`.
  static func resourceURL(_ name: String, in bundle: Bundle? = nil) -> URL? {
    let source = bundle ?? WebHost.resourceBundle(module: .module)
    if let direct = source.url(forResource: name, withExtension: "js", subdirectory: "Render") {
      return direct
    }
    if bundle == nil, source !== Bundle.main {
      return Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "Render")
    }
    return nil
  }

  private static func loadScript(_ name: String, in bundle: Bundle? = nil) -> String {
    guard let url = resourceURL(name, in: bundle),
      let data = try? Data(contentsOf: url, options: .mappedIfSafe)
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }

  /// Reads bundled scripts once off the main thread and populates the shared cache.
  static func warmUp() {
    let shouldStart = cache.withLock { state -> Bool in
      guard !state.warming && (state.katex == nil || state.mermaid == nil || state.mermaidHost == nil)
      else { return false }
      state.warming = true
      return true
    }
    guard shouldStart else { return }
    Task.detached(priority: .utility) {
      let loadedKatex = loadScript("katex.min")
      let loadedMermaid = loadScript("mermaid.min")
      let loadedMermaidHost = loadScript("mermaid-host")
      cache.withLock { state in
        if state.katex == nil { state.katex = loadedKatex }
        if state.mermaid == nil { state.mermaid = loadedMermaid }
        if state.mermaidHost == nil { state.mermaidHost = loadedMermaidHost }
        state.warming = false
      }
    }
  }

  static var katex: String {
    if let cached = cache.withLock({ $0.katex }) { return cached }
    let loaded = loadScript("katex.min")
    return cache.withLock { state in
      if let existing = state.katex { return existing }
      state.katex = loaded
      return loaded
    }
  }

  static var mermaid: String {
    if let cached = cache.withLock({ $0.mermaid }) { return cached }
    let loaded = loadScript("mermaid.min")
    return cache.withLock { state in
      if let existing = state.mermaid { return existing }
      state.mermaid = loaded
      return loaded
    }
  }

  static var mermaidHost: String {
    if let cached = cache.withLock({ $0.mermaidHost }) { return cached }
    let loaded = loadScript("mermaid-host")
    return cache.withLock { state in
      if let existing = state.mermaidHost { return existing }
      state.mermaidHost = loaded
      return loaded
    }
  }
}
