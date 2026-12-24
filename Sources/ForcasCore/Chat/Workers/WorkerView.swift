import Foundation
import Observation
import OrcaProtocol

/// A Worker shown in place of the chat that dispatched it. The sidebar keeps that chat selected, so this
/// says all there is to know about what is on screen.
public struct WorkerView: Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    /// Live. It takes messages like any other chat.
    case chat(session: String)
    case terminal(OrcaTerminal)
    /// The Worker is gone. The chat shows what it wrote and takes nothing.
    case record(WorkerRecord)
  }

  public let link: WorkerLink
  public internal(set) var content: Content
  /// The row it was opened from. The live one is in `CompanionStore.workers`.
  public let worker: OrcaChatWorker?
  /// The host it runs on, which can be another one than its parent's.
  public let source: String
  public let host: String
  /// Its own files.
  public let workspace: OrcaWorkspace.Key?

  public var dispatchId: String? { link.dispatchId }
  /// What it was asked to do.
  public var title: String { worker.map { $0.title.isEmpty ? $0.name : $0.title } ?? "Worker" }
  public var isReadOnly: Bool { if case .record = content { true } else { false } }
  public var terminal: OrcaTerminal? { if case .terminal(let terminal) = content { terminal } else { nil } }
  /// The chat to show. A record has one of its own, which no host knows.
  public var session: String? {
    switch content {
    case .chat(let session): session
    case .record(let record): Self.recordID(record)
    case .terminal: nil
    }
  }

  var subject: WorkerSubject? {
    switch content {
    case .chat(let session): .session(session)
    case .terminal(let terminal): .terminal(terminal.id)
    case .record: nil
    }
  }

  static func recordID(_ record: WorkerRecord) -> String { "worker-record:" + record.dispatchId }
}

/// A chat that no row of the sidebar stands for.
struct GuestChat: Equatable, Sendable {
  let session: String
  let workspace: OrcaWorkspace.Key?
  var agent: String?
  /// All there is of a Worker that can't be opened any more. Nothing is asked of the host then.
  var record: [OrcaChatItem]?
}

extension WorkerRecord {
  var items: [OrcaChatItem] {
    switch content {
    case .chat(let items): return items
    case .terminal(let lines):
      let text = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
      guard !text.isEmpty else { return [] }
      // The output can hold fences of its own.
      let longest = text.split { $0 != "`" }.map(\.count).max() ?? 0
      let fence = String(repeating: "`", count: max(3, longest + 1))
      return [
        OrcaChatItem(
          itemId: "output", sequence: 0, observedAt: 0,
          kind: .assistantMessage(text: "\(fence)text\n\(text)\n\(fence)", isStreaming: false))
      ]
    }
  }
}

/// The Workers of a chat whose own feeds stopped because one of them took its place.
@MainActor
@Observable
public final class WorkerRosterFeed {
  let session: String
  private let dock: WorkerDockFeed
  private let located: SessionWorkersFeed

  public var roster: ChatWorkerRoster {
    ChatWorkerRoster(identities: dock.identities, entries: dock.rows, located: located.workers)
  }

  init(_ feeds: ChatWorkerFeeds, client: any OrcaUnaryRpcTransport) {
    session = feeds.session
    dock = WorkerDockFeed(continuing: feeds.dock, client: client)
    located = SessionWorkersFeed(continuing: feeds.sessionWorkers, client: client)
  }

  func refresh() { located.refresh() }

  func stop() {
    dock.stop()
    located.stop()
  }
}

/// When Orca will close the Worker on screen, and the way to keep it.
@MainActor
@Observable
public final class WorkerClosingFeed {
  public private(set) var closing: WorkerClosing = .never
  public private(set) var sending = false
  /// Keep Open did not arrive. The countdown goes on, and the button says Retry.
  public private(set) var failed = false

  @ObservationIgnored private let subject: WorkerSubject
  @ObservationIgnored private let client: WorkerClient
  @ObservationIgnored private let interval: Duration?
  @ObservationIgnored private var writes = 0
  @ObservationIgnored private var task: Task<Void, Never>?

  init(_ subject: WorkerSubject, client: any OrcaUnaryRpcTransport, interval: Duration? = nil) {
    self.subject = subject
    self.client = WorkerClient(client)
    self.interval = interval
  }

  func start() {
    guard task == nil else { return }
    task = Task { [weak self, subject, client, interval] in
      while !Task.isCancelled {
        let before = self?.writes
        do {
          let reading = try await client.closing(subject)
          guard let self, !Task.isCancelled else { return }
          // An answer from before Keep Open would bring the countdown back.
          if before == self.writes, self.closing != reading { self.closing = reading }
        } catch {
          if WorkerSubscription.refused((error as? OrcaRpcError)?.situation) { return }
        }
        let pause = interval ?? self?.closing.pollInterval ?? .seconds(60)
        do { try await Task.sleep(for: pause) } catch { return }
      }
    }
  }

  public func keepOpen() async {
    guard case .at = closing, !sending else { return }
    sending = true
    failed = false
    defer { sending = false }
    do {
      let answer = try await client.keepOpen(subject)
      writes += 1
      closing = answer
    } catch {
      failed = true
    }
  }

  func stop() {
    task?.cancel()
    task = nil
  }

  deinit { task?.cancel() }
}

extension ChatWorkerFeeds {
  /// The Workers menu and its number.
  public var roster: ChatWorkerRoster {
    ChatWorkerRoster(identities: dock.identities, entries: dock.rows, located: sessionWorkers.workers)
  }
}
