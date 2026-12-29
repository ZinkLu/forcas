import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Shared by the rail and the New Bot dialog.
struct BotAvatarButton: View {
  let draft: BotAvatarDraft
  let action: () -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Picture(draft: draft, size: 20)
        Glyph("chevron-down").foregroundStyle(glass.secondary)
      }.padding(.horizontal, 4).frame(height: 28).background { FieldSurface() }.highlightOnHover()
    }.glassControl().help("Choose Avatar").accessibilityLabel("Choose Avatar")
  }
}

private struct Picture: View {
  let draft: BotAvatarDraft
  var current: CompanionIcon? = nil
  let size: CGFloat
  @Environment(\.glassPalette) private var glass

  var body: some View {
    if let upload = draft.upload {
      IdentityGlyph(icon: .bot(data: upload.png, avatar: nil, color: ""), size: size)
    } else if let mascot = draft.mascot {
      MascotPicture(mascot: mascot, size: size)
    } else {
      IdentityGlyph(icon: current ?? .asset("bot"), size: current == nil ? min(size, 24) : size)
        .foregroundStyle(glass.secondary).frame(width: size, height: size)
        .glassBox(glass.hover, radius: 8, stroke: glass.subtle)
    }
  }
}

private struct MascotPicture: View {
  let mascot: OrcaBotMascot
  let size: CGFloat
  @State private var bytes: Data?

  var body: some View {
    IdentityGlyph(icon: .bot(data: bytes, avatar: mascot.avatar, color: ""), size: size)
      .task(id: mascot.id) {
        let data = await SidebarArtwork.shared.mascot(mascot.id)
        if !Task.isCancelled { bytes = data }
      }
  }
}

struct BotAvatarDialog: View {
  let ui: CompanionUI
  @ObservedObject private var store: CompanionStore
  private let bot: ManagedBot?
  private let form: BotForm?
  @State private var draft: BotAvatarDraft
  @State private var problem: String?
  @State private var generator: BotAvatarGenerator?
  @State private var signedOut = false
  @State private var prompt = ""
  @State private var work: Task<Void, Never>?
  @State private var saving = false
  @FocusState private var focus: Field?
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime

  private enum Field { case prompt }

  init(ui: CompanionUI, bot: ManagedBot? = nil, form: BotForm? = nil) {
    self.ui = ui
    store = ui.store
    self.bot = bot
    self.form = form
    _draft = State(initialValue: form?.avatar ?? BotAvatarDraft())
  }

  private var current: CompanionRow? { bot.flatMap { store.snapshot.row($0.target) } }
  private var name: String {
    if let bot { return bot.bot.name }
    if let form, !form.name.isEmpty { return form.name }
    return "New Bot"
  }

  var body: some View {
    CreationDialog(ui: ui, title: "Bot Avatar", top: 144) {
      VStack(spacing: 12) {
        HStack(spacing: 12) {
          Picture(draft: draft, current: current?.icon, size: 64)
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
              Text(verbatim: name).font(CompanionType.label.medium).foregroundStyle(glass.primary)
                .lineLimit(1).truncationMode(.middle)
              if let host = bot?.host ?? form?.host?.title {
                HostTag(title: host, inPanel: true).lineLimit(1).frame(maxWidth: 96, alignment: .leading)
              }
            }
            HStack(spacing: 8) {
              PillButton("Choose File…", symbol: "photo", action: chooseFile)
              PillButton("Shuffle", symbol: "shuffle") {
                problem = nil
                draft.shuffle(current: bot?.bot.avatar)
              }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.disabled(work != nil || saving)
        mascots.disabled(work != nil || saving)
        if work != nil { LoadingLine(label: "Preparing avatar", height: 4) }
        if let generator {
          generateRow(generator).disabled(saving)
        } else if signedOut {
          Text("Sign in to Codex to generate avatars.").font(CompanionType.caption.regular)
            .foregroundStyle(glass.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        if let problem { FormProblem(text: problem) }
      }
    } actions: {
      ActionButton(title: "Cancel", isMain: false, width: 76) { ui.show(nil) }.disabled(saving)
      ActionButton(title: saving ? "Saving…" : bot == nil ? "Use Avatar" : "Save", width: 100, action: save)
        .disabled(!draft.changed || work != nil || saving || store.busy)
    }.task {
      guard runtime, let local = BotAvatarGenerator.local() else { return }
      let capability = await local.availability()
      guard !Task.isCancelled else { return }
      if capability == .ready { generator = local }
      signedOut = capability == .signedOut
    }.onDisappear { work?.cancel() }
  }

  private var mascots: some View {
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(40), spacing: 8), count: 7), spacing: 8) {
      ForEach(OrcaBotMascot.choices) { mascot in
        let selected = draft.upload == nil && (draft.mascot?.avatar ?? bot?.bot.avatar) == mascot.avatar
        Button {
          problem = nil
          draft.choose(mascot)
        } label: {
          MascotPicture(mascot: mascot, size: 32).frame(width: 40, height: 40)
            .highlightOnHover().overlay {
              if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(glass.accent, lineWidth: 2) }
            }
        }.glassControl().accessibilityLabel("Mascot \(mascot.id)")
          .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
  }

  private func generateRow(_ generator: BotAvatarGenerator) -> some View {
    let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let canGenerate = !text.isEmpty && text.utf16.count <= BotAvatarGenerator.descriptionLimit
    func generate() {
      guard canGenerate, work == nil, !saving else { return }
      load(failure: "Couldn’t generate an avatar with Codex") {
        let data = try await generator.generate(text)
        return try BotAvatarImage.prepare(data)
      }
    }
    return VStack(spacing: 4) {
      HStack(spacing: 8) {
        EntryField(
          name: "Avatar description", text: $prompt, prompt: "Describe an avatar",
          isWrong: !text.isEmpty && !canGenerate, focus: $focus, id: .prompt, submit: generate
        ).disabled(work != nil)
        if work != nil {
          ActionButton(title: "Stop", isMain: false, width: 76) { work?.cancel() }
        } else {
          ActionButton(title: "Generate with Codex", isMain: false, width: 148, action: generate)
            .disabled(!canGenerate)
        }
      }
      if !text.isEmpty && !canGenerate {
        FormProblem(text: "Use up to \(BotAvatarGenerator.descriptionLimit) characters")
      }
    }
  }

  private func chooseFile() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = BotAvatarImage.types
    panel.allowsMultipleSelection = false
    panel.applyPresentationLevel(.normal)
    panel.prompt = "Choose"
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      load(failure: "Couldn’t open the image") { try BotAvatarImage.load(url) }
    }
  }

  private func load(failure: String, _ operation: @escaping @Sendable () async throws -> OrcaBotPicture) {
    guard work == nil else { return }
    problem = nil
    work = Task {
      defer { work = nil }
      do {
        let picture = try await operation()
        if !Task.isCancelled { draft.choose(picture) }
      } catch {
        guard !Task.isCancelled else { return }
        problem = (error as? BotAvatarImage.Problem)?.localizedDescription ?? failure
      }
    }
  }

  private func save() {
    if let form {
      form.avatar = draft
      ui.show(nil)
    } else if let bot {
      saving = true
      let opening = ui.opening
      Task {
        let saved = await store.saveAvatar(draft, for: bot)
        saving = false
        guard ui.overlay == .botAvatar(bot), ui.opening == opening else { return }
        if saved {
          ui.show(nil)
        } else {
          problem = store.error ?? "Couldn’t save the Bot avatar"
          store.error = nil
        }
      }
    }
  }
}
