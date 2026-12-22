import Foundation
import Observation
import OrcaProtocol

/// One clone on a host. It goes on without its form, and outlives the connection it was started on.
@MainActor
@Observable
public final class ProjectClone: Identifiable {
  public enum State: Equatable, Sendable {
    case cloning
    /// The connection was lost first. The host may go on, so nothing is started again by itself.
    case unknown
    case done
    case cancelled
    /// Mostly Git's own words.
    case failed(String)
  }

  /// Names the clone for its host too, which needs that to cancel it.
  public let id = UUID()
  public let source: String
  public let url: String
  public let parent: String
  public let folder: String
  public let canCancel: Bool
  public internal(set) var state = State.cloning
  public internal(set) var isCancelling = false
  /// The host could not say that it stopped.
  public internal(set) var cancelFailed = false
  /// Set this to false when the form closes. The project then joins the sidebar and nothing else moves.
  public var opensWhenDone = true

  init(source: String, url: String, parent: String, folder: String, canCancel: Bool) {
    self.source = source
    self.url = url
    self.parent = parent
    self.folder = folder
    self.canCancel = canCancel
  }

  /// Where the project will be. A lost answer is found by it.
  public var path: String { OrcaHostPath.join(parent, folder) }

  var isOpen: Bool { state == .cloning || state == .unknown }

  /// What stands beside the progress line, or in its place.
  public var note: String? {
    switch state {
    case .cloning: cancelFailed ? "Couldn’t confirm the cancel." : nil
    case .unknown:
      cancelFailed
        ? "Couldn’t confirm the cancel. The host may still be cloning."
        : "Connection lost. The host may still be cloning."
    case .failed(let reason): reason
    case .done, .cancelled: nil
    }
  }
}

/// A project to add to one host. What was typed stays when something fails.
@MainActor
@Observable
public final class NewProject {
  /// What a clone's check is about.
  struct Clone: Equatable {
    let source: String
    let url: String
    let parent: String
    let folder: String?
  }

  /// The host's workspace source.
  public private(set) var source: String
  /// A folder that is already there. It can start with `~`.
  public var path = ""
  public var url = ""
  /// Where the clone's folder goes. The host suggests one.
  public var parent = ""
  /// Empty takes the repository's own name.
  public var folder = ""
  /// Without Git a host can only add folders.
  public internal(set) var hasGit = true
  /// What the host says about the clone's folder. Nil until it was asked, and on older hosts.
  public internal(set) var target: OrcaCloneTarget?
  /// The folder that is being looked through.
  public internal(set) var listing: OrcaServerFolder?
  public internal(set) var isChecking = false
  public internal(set) var isAdding = false
  public internal(set) var problem: String?
  /// The clone this form started last. It keeps the reason when that one failed.
  public internal(set) var clone: ProjectClone?
  /// The host's own suggestion, so moving to another host replaces it and never what a person typed.
  var suggestedParent: String?

  public init(source: String) { self.source = source }

  /// Another host has other folders. The URL stays.
  public func move(to source: String) {
    guard source != self.source else { return }
    self.source = source
    path = ""
    if parent == suggestedParent { parent = "" }
    suggestedParent = nil
    hasGit = true
    target = nil
    listing = nil
    isChecking = false
    problem = nil
    clone = nil
  }

  var draft: Clone {
    let name = folder.trimmingCharacters(in: .whitespacesAndNewlines)
    return Clone(
      source: source, url: url.trimmingCharacters(in: .whitespacesAndNewlines),
      parent: parent.trimmingCharacters(in: .whitespacesAndNewlines), folder: name.isEmpty ? nil : name)
  }

  public var canClone: Bool {
    hasGit && !isAdding && clone?.state != .cloning && ProjectClient.isCloneURL(draft.url)
      && ProjectClient.isUsable(draft.parent) && target?.conflict == nil
  }
}

extension CompanionStore {
  /// The host's own sentence when it sent one. It says what to fix, and no fixed text could.
  static func words(for error: any Error, else fallback: String) -> String {
    if let own = error as? OrcaProjectProblem { return own.localizedDescription }
    return (error as? OrcaRpcError)?.hostMessage ?? fallback
  }

  private func projects(on item: WorkspaceSource) async throws -> ProjectClient {
    guard item.isReachable, let client = item.session.transport else { throw OrcaRpcError.closed }
    let capabilities = try await item.session.connection.readCapabilities()
    return ProjectClient(client, capabilities: capabilities, isPaired: item.session.wsClient != nil)
  }

  /// Reads what the form shows before anything is typed. Call it again after the host changed.
  public func prepare(_ form: NewProject) async {
    guard let item = source(form.source), let client = try? await projects(on: item) else { return }
    async let git = try? client.hasGit()
    let parent = try? await client.defaultParent()
    let hasGit = await git ?? true
    guard form.source == item.id, !Task.isCancelled else { return }
    form.hasGit = hasGit
    form.suggestedParent = parent
    if form.parent.isEmpty, let parent { form.parent = parent }
  }

  /// Asks the host about the clone's folder. Call it after every change: it waits until the typing pauses.
  public func check(_ form: NewProject) async {
    let draft = form.draft
    form.target = nil
    form.problem = nil
    form.isChecking = false
    guard let item = source(draft.source), item.isReachable, ProjectClient.isCloneURL(draft.url),
      ProjectClient.isUsable(draft.parent)
    else { return }
    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
    guard form.draft == draft else { return }
    form.isChecking = true
    defer { if form.draft == draft { form.isChecking = false } }
    do {
      let client = try await projects(on: item)
      let target = try await client.checkClone(draft.url, into: draft.parent, folder: draft.folder)
      if form.draft == draft, !Task.isCancelled { form.target = target }
    } catch {
      // A lost connection shows on the host itself.
      guard form.draft == draft, !Task.isCancelled else { return }
      form.problem = (error as? OrcaRpcError)?.hostMessage
    }
  }

  /// Lists one of the host's folders, for picking. Empty is the home folder.
  public func browse(_ path: String, in form: NewProject) async {
    guard let item = source(form.source) else { return }
    let shown = form.listing
    do {
      let folder = try await projects(on: item).browse(path)
      guard form.source == item.id, form.listing == shown, !Task.isCancelled else { return }
      form.listing = folder
      form.problem = nil
    } catch {
      guard form.source == item.id, form.listing == shown, !Task.isCancelled else { return }
      form.problem = Self.words(for: error, else: "Couldn’t open this folder.")
    }
  }

  /// Adds the form's folder.
  @discardableResult
  public func addFolder(_ form: NewProject) async -> Bool {
    guard !form.isAdding, let item = source(form.source) else { return false }
    let route = routeID
    form.isAdding = true
    form.problem = nil
    defer { form.isAdding = false }
    do {
      let added = try await add(form.path, on: item)
      await reveal(added.id, on: item, ifStill: route)
      return true
    } catch {
      form.problem = Self.words(for: error, else: "Couldn’t add the project")
      return false
    }
  }

  /// The host writes out `~` and knows whether the folder is a repository. Orca refuses a plain folder
  /// that is sent as one.
  func add(_ path: String, on item: WorkspaceSource) async throws -> OrcaRepository {
    let client = try await projects(on: item)
    let typed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !typed.isEmpty else { throw OrcaProjectProblem.relativePath }
    do {
      let folder = try await client.browse(typed)
      return try await client.add(folder.path, isRepository: folder.isRepository)
    } catch let error as OrcaRpcError where error.code == "method_not_found" {
      return try await client.add(typed, isRepository: true)
    }
  }

  /// Lists what was added. It opens only while the person has not gone elsewhere, on the host it is on:
  /// another host can have the same project.
  func reveal(_ repository: String, on item: WorkspaceSource, ifStill route: UUID?) async {
    await item.session.reloadWorkspaces()
    rebuild()
    guard let route, route == routeID, !files.dirty, !files.saving else { return }
    let catalog = item.session.navigation.catalog
    if let tree = catalog?.workspaces.first(where: { $0.repoId == repository && $0.id.host == "local" }) {
      await select(.worktree(source: item.id, key: tree.id, tab: nil))
    } else if let project = catalog?.projects.first(where: { $0.repositories.contains(repository) }) {
      await select(.project(source: item.id, id: project.id))
    }
  }

  // MARK: - Clones

  /// Starts to clone and returns. `clones` keeps it while it runs, and after a failure until it is dismissed.
  /// - Returns: Nil when the form can't be cloned as it is. The form then says why.
  @discardableResult
  public func startClone(_ form: NewProject) async -> ProjectClone? {
    guard form.canClone, let item = source(form.source) else { return nil }
    let draft = form.draft
    let route = routeID
    form.isAdding = true
    form.problem = nil
    defer { form.isAdding = false }
    // The last one may have gone well after all.
    await followClones(on: item.id, opening: form.clone)
    if form.clone?.state == .done { return form.clone }
    do {
      let client = try await projects(on: item)
      let target = try await client.checkClone(draft.url, into: draft.parent, folder: draft.folder)
      guard form.draft == draft else { return nil }
      form.target = target
      guard target?.conflict == nil else { return nil }
      let folder = draft.folder ?? target?.folderName
      let clone = ProjectClone(
        source: item.id, url: draft.url, parent: draft.parent, folder: folder ?? Self.folder(of: draft.url),
        canCancel: client.canCancel(target))
      let sharesFolder = { (other: ProjectClone) in
        other.source == clone.source && OrcaHostPath.isSame(other.path, clone.path)
      }
      if let running = clones.first(where: { sharesFolder($0) && $0.state == .cloning }) {
        form.clone = running
        return running
      }
      clones.removeAll(where: sharesFolder)
      clones.append(clone)
      form.clone = clone
      Task { await run(clone, with: client, into: folder, route: route) }
      return clone
    } catch {
      form.problem = Self.words(for: error, else: "Couldn’t reach this host. Try again.")
      return nil
    }
  }

  /// The name Git gives a clone when nobody names it.
  static func folder(of url: String) -> String {
    let last = url.split { $0 == "/" || $0 == ":" }.last.map(String.init) ?? url
    return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
  }

  private func run(_ clone: ProjectClone, with client: ProjectClient, into folder: String?, route: UUID)
    async
  {
    do {
      let result = try await client.clone(
        clone.url, into: clone.parent, folder: folder, operation: clone.canCancel ? clone.id : nil)
      guard clone.isOpen else { return }
      switch result {
      case .added(let repository): await finish(clone, as: repository.id, route: route)
      case .cancelled: end(clone, as: .cancelled)
      }
    } catch {
      guard clone.state == .cloning else { return }
      guard error is CancellationError || (error as? OrcaRpcError)?.leavesOutcomeUnknown == true else {
        clone.state = .failed(Self.words(for: error, else: "Couldn’t clone the repository"))
        return
      }
      clone.state = .unknown
      // Only the answer may have been lost, and not the connection.
      await followClones(on: clone.source)
    }
  }

  private func finish(_ clone: ProjectClone, as repository: String, route: UUID?) async {
    end(clone, as: .done)
    guard let item = source(clone.source) else { return }
    await reveal(repository, on: item, ifStill: clone.opensWhenDone ? route : nil)
  }

  private func end(_ clone: ProjectClone, as state: ProjectClone.State) {
    clone.state = state
    clones.removeAll { $0 === clone }
  }

  /// Looks for clones whose answer was lost. A project at a clone's path means that it went well. Nothing
  /// there means nothing: the host may still be at it.
  /// - Parameter opening: Minutes can have passed, so only a clone somebody asks about now opens.
  func followClones(on id: String, opening asked: ProjectClone? = nil) async {
    func lost() -> [ProjectClone] { clones.filter { $0.source == id && $0.state == .unknown } }
    guard !lost().isEmpty, let item = source(id), let client = try? await projects(on: item),
      let known = try? await client.repositories()
    else { return }
    for clone in lost() {
      guard let found = known.first(where: { OrcaHostPath.isSame($0.path, clone.path) }) else { continue }
      await finish(clone, as: found.id, route: clone === asked ? routeID : nil)
    }
  }

  public func cancel(_ clone: ProjectClone) async {
    guard clone.canCancel, clone.isOpen, !clone.isCancelling, let item = source(clone.source) else { return }
    clone.isCancelling = true
    clone.cancelFailed = false
    defer { clone.isCancelling = false }
    let outcome = try? await projects(on: item).cancelClone(clone.id)
    guard clone.isOpen else { return }
    switch outcome {
    case .cancelled: end(clone, as: .cancelled)
    case .finished:
      // It ended before the cancel. While its own answer can still come, that one decides.
      guard clone.state == .unknown else { return }
      await followClones(on: clone.source)
      if clone.state == .unknown { clone.state = .failed("The clone didn’t finish. Try again.") }
    case .unconfirmed, nil: clone.cancelFailed = true
    }
  }

  /// Forgets a clone that failed, or whose end nobody knows.
  public func dismiss(_ clone: ProjectClone) {
    guard clone.state != .cloning else { return }
    clones.removeAll { $0 === clone }
  }
}
