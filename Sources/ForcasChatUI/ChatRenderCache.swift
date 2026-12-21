import Foundation
import SwiftUI
import os

/// Thread-safe bounded LRU cache with both entry-count and byte-cost limits.
final class BoundedLRUCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
  private struct Entry {
    var value: Value
    let cost: Int
    var prev: Key?
    var next: Key?
  }

  private struct State {
    var map: [Key: Entry] = [:]
    var head: Key?
    var tail: Key?
    var totalCost = 0
  }

  private let maxCount: Int
  private let maxCost: Int
  private let storage: OSAllocatedUnfairLock<State>

  init(maxCount: Int, maxCost: Int) {
    self.maxCount = max(1, maxCount)
    self.maxCost = max(1, maxCost)
    self.storage = OSAllocatedUnfairLock(initialState: State())
  }

  func get(_ key: Key) -> Value? {
    storage.withLock { state in
      guard let entry = state.map[key] else { return nil }
      moveToHead(key, in: &state)
      return entry.value
    }
  }

  func set(_ value: Value, for key: Key, cost: Int) {
    let clampedCost = max(1, cost)
    guard clampedCost <= maxCost else { return }
    storage.withLock { state in
      if let existing = state.map[key] {
        state.totalCost -= existing.cost
        removeNode(key, in: &state)
      }
      let entry = Entry(value: value, cost: clampedCost, prev: nil, next: state.head)
      if let oldHead = state.head {
        state.map[oldHead]?.prev = key
      } else {
        state.tail = key
      }
      state.map[key] = entry
      state.head = key
      state.totalCost += clampedCost

      while state.map.count > maxCount || state.totalCost > maxCost, let lru = state.tail {
        if let victim = state.map[lru] {
          state.totalCost -= victim.cost
        }
        removeNode(lru, in: &state)
        state.map.removeValue(forKey: lru)
      }
    }
  }

  func removeAll() {
    storage.withLock { state in
      state.map.removeAll()
      state.head = nil
      state.tail = nil
      state.totalCost = 0
    }
  }

  var count: Int {
    storage.withLock { $0.map.count }
  }

  private func moveToHead(_ key: Key, in state: inout State) {
    guard state.head != key else { return }
    removeNode(key, in: &state)
    state.map[key]?.prev = nil
    state.map[key]?.next = state.head
    if let oldHead = state.head {
      state.map[oldHead]?.prev = key
    } else {
      state.tail = key
    }
    state.head = key
  }

  private func removeNode(_ key: Key, in state: inout State) {
    guard let entry = state.map[key] else { return }
    if let prev = entry.prev {
      state.map[prev]?.next = entry.next
    } else {
      state.head = entry.next
    }
    if let next = entry.next {
      state.map[next]?.prev = entry.prev
    } else {
      state.tail = entry.prev
    }
  }
}

enum ChatRenderCache {
  struct MarkdownKey: Hashable, Sendable {
    let text: String
    let assistant: Bool
    let streaming: Bool
    let directiveLimit: Int
  }

  struct CodeKey: Hashable, Sendable {
    let source: String
    let language: String
    let dark: Bool
  }

  static let markdown = BoundedLRUCache<MarkdownKey, [ChatMarkdown]>(
    maxCount: 256, maxCost: 4 * 1024 * 1024)
  static let code = BoundedLRUCache<CodeKey, AttributedString>(
    maxCount: 128, maxCost: 4 * 1024 * 1024)
  static let inline = BoundedLRUCache<String, AttributedString>(
    maxCount: 512, maxCost: 2 * 1024 * 1024)

  static func clearAll() {
    markdown.removeAll()
    code.removeAll()
    inline.removeAll()
  }
}
