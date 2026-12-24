import ForcasChatUI
import ForcasCore
import SwiftUI

/// What moves between this Mac and the server whose files are open.
// elyx: blocks/right-drawer-tree.elyx#transferRow
struct TransferStrip: View {
  static let row: CGFloat = 44
  static let limit = 3

  let transfers: [FileTransfer]
  let store: FileTransferStore
  let reveal: (URL) -> Void
  @Environment(\.glassPalette) private var glass

  static func height(rows: Int) -> CGFloat { row * CGFloat(min(limit, rows)) }

  var body: some View {
    if !transfers.isEmpty {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(transfers) { transfer in
            TransferRow(transfer: transfer, store: store, reveal: reveal)
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .frame(height: Self.height(rows: transfers.count))
        .overlay(alignment: .top) {
          Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline).allowsHitTesting(false)
        }
    }
  }
}

/// How one state of a transfer looks.
struct TransferLook: Equatable {
  let icon: String
  let label: String
  /// Nil while there is nothing to measure yet.
  var percent: String?
  /// The second line. Nil: the bar is there.
  var note: String?
  var isFailed = false

  init(_ state: FileTransfer.State, isUpload: Bool, percent: Int? = nil, note: String? = nil) {
    switch state {
    case .done:
      icon = "check"
      label = isUpload ? "Uploaded" : "Downloaded"
      self.note = note ?? (isUpload ? "Uploaded" : "Reveal in Finder")
    case .failed:
      icon = "alert-circle"
      label = "Failed"
      self.note = note
      isFailed = true
    case .queued, .preparing, .running, .finishing, .cancelled:
      icon = isUpload ? "upload" : "download"
      label = isUpload ? "Uploading" : "Downloading"
      if state == .running || state == .finishing { self.percent = percent.map { "\($0)%" } }
    }
  }

  @MainActor init(_ transfer: FileTransfer) {
    self.init(
      transfer.state, isUpload: transfer.isUpload, percent: transfer.percent, note: transfer.note)
  }
}

private struct TransferRow: View {
  let transfer: FileTransfer
  let store: FileTransferStore
  let reveal: (URL) -> Void
  @Environment(\.glassPalette) private var glass

  /// Where a click on the row leads: to a finished download.
  private var landed: URL? { transfer.state == .done ? transfer.file : nil }

  var body: some View {
    HStack(spacing: 8) {
      if let landed {
        Button {
          reveal(landed)
        } label: {
          words
        }.glassControl()
      } else {
        words
      }
      actions
    }.padding(.leading, 16).padding(.trailing, 8).frame(height: TransferStrip.row)
      .contentShape(Rectangle()).help(transfer.detail ?? transfer.title)
      // The pointer keeps a finished row where it is.
      .onHover { store.hold(transfer, $0) }
  }

  private var words: some View {
    let look = TransferLook(transfer)
    return HStack(spacing: 8) {
      Glyph(look.icon).foregroundStyle(look.isFailed ? glass.error : glass.secondary)
        .accessibilityLabel(look.label)
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 8) {
          Text(verbatim: transfer.title).font(CompanionType.caption.regular)
            .foregroundStyle(glass.primary).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
          if let percent = look.percent {
            Text(verbatim: percent).font(CompanionType.micro.regular).monospacedDigit()
              .foregroundStyle(glass.secondary)
          }
        }.frame(height: 16)
        Group {
          if let note = look.note {
            Text(verbatim: note).font(CompanionType.micro.regular)
              .foregroundStyle(look.isFailed ? glass.error : landed == nil ? glass.secondary : glass.primary)
          } else {
            bar
          }
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 16)
      }.lineLimit(1)
    }.contentShape(Rectangle())
  }

  private var bar: some View {
    let share = CGFloat(transfer.percent ?? 0) / 100
    return Capsule().fill(glass.accentQuotaTrack).frame(height: 2)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule().fill(glass.accentQuotaFill).frame(width: proxy.size.width * share)
        }
      }.accessibilityHidden(true)
  }

  private var actions: some View {
    HStack(spacing: 0) {
      if transfer.canRetry {
        IconAction("Retry", "refresh", side: 28, size: 12, svg: true) { store.retry(transfer) }
      }
      IconAction(isOver ? "Dismiss" : "Cancel", "x-close", side: 28, size: 12, svg: true) {
        if isOver { store.dismiss(transfer) } else { store.cancel(transfer) }
      }.disabled(transfer.state == .finishing)
    }.foregroundStyle(glass.secondary)
  }

  private var isOver: Bool { transfer.state == .done || transfer.problem != nil }
}
