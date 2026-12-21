import AppKit
import ImageIO
import OrcaProtocol
import SwiftUI
import UniformTypeIdentifiers

extension ChatComposerActions {
  /// Only hand the host explicit clipboard objects. A string that looks like a path stays text.
  func paste(_ board: NSPasteboard, selection: NSRange, images: Bool) -> Bool {
    if let pasteTextAttachment, let text = board.string(forType: .string),
      text.utf8.count >= 32 * 1024, pasteTextAttachment(text, selection)
    {
      return true
    }
    guard images else { return false }
    if let importImages,
      let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        as? [URL],
      !urls.isEmpty, urls.allSatisfy(\.isFileURL)
    {
      importImages(urls)
      return true
    }
    guard let pasteImages, let items = board.pasteboardItems, !items.isEmpty else { return false }
    let jpeg = NSPasteboard.PasteboardType(UTType.jpeg.identifier)
    let batch = items.compactMap { item -> Data? in
      if let raw = item.data(forType: .png) ?? item.data(forType: jpeg) { return raw }
      guard let tiff = item.data(forType: .tiff), let pixels = NSBitmapImageRep(data: tiff) else {
        return nil
      }
      return pixels.representation(using: .png, properties: [:])
    }
    guard batch.count == items.count else { return false }
    pasteImages(batch)
    return true
  }
}

struct ComposerAttachments: View {
  let images: [ComposerImage]
  let text: [ComposerTextAttachment]
  let remove: (UUID) -> Void
  let removeText: ((UUID) -> Void)?
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let thumbnails = images.contains { $0.data != nil }
    ScrollView(.horizontal) {
      HStack(spacing: 6) {
        ForEach(text) { file in
          let glass = Glass(scheme)
          HStack(spacing: 4) {
            Image(systemName: "doc.text")
            Text(verbatim: file.title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 160)
            if let removeText {
              Button {
                removeText(file.id)
              } label: {
                Image(systemName: "xmark").font(.system(size: 9)).frame(width: 16, height: 16)
              }.composerControl().accessibilityLabel("Remove " + file.title)
            }
          }.padding(.horizontal, 6).frame(height: 24).font(.system(size: 11))
            .foregroundStyle(glass.secondary).glassBox(glass.sheet, radius: 5, stroke: glass.strong)
        }
        ForEach(Array(images.enumerated()), id: \.element.id) { number, image in
          Thumbnail(image: image, number: number + 1, large: thumbnails, glass: Glass(scheme)) {
            remove(image.id)
          }.transition(.opacity.combined(with: .scale(scale: 0.95)))
        }
      }
    }.frame(height: thumbnails ? 58 : 24).scrollIndicators(.never, axes: [.vertical, .horizontal])
      .animation(reduce ? nil : .spring(duration: 0.22), value: images.map(\.id) + text.map(\.id))
  }

  private struct Thumbnail: View {
    let image: ComposerImage
    let number: Int
    let large: Bool
    let glass: Glass
    let remove: () -> Void
    @State private var bitmap: CGImage?
    @State private var hover = false

    var body: some View {
      ZStack(alignment: .topTrailing) {
        if large {
          ZStack(alignment: .bottomLeading) {
            if let bitmap {
              Image(decorative: bitmap, scale: 2).resizable().scaledToFill()
                .frame(width: 80, height: 58).clipped()
            } else {
              Image(systemName: "photo").foregroundStyle(glass.secondary).frame(width: 80, height: 58)
            }
            badge.glassBox(glass.overlay, radius: 4, stroke: glass.subtle).padding(4)
          }.glassBox(glass.card, radius: 8, stroke: glass.strong).clipShape(.rect(cornerRadius: 8))
        } else {
          HStack(spacing: 3) {
            Image(systemName: "photo")
            badge
            Text(verbatim: image.title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 104)
          }.font(.system(size: 10)).foregroundStyle(glass.secondary)
            .padding(.leading, 6).padding(.trailing, 24).frame(height: 24)
            .glassBox(glass.sheet, radius: 5, stroke: glass.strong)
        }
        Button(action: remove) {
          Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
            .foregroundStyle(glass.primary).frame(width: 18, height: 18)
            .background(glass.overlay, in: Circle())
            .overlay { Circle().strokeBorder(glass.strong, lineWidth: 0.5) }
        }.composerControl().padding(3).opacity(hover || !large ? 1 : 0)
          .accessibilityLabel("Remove image \(number)").help("Remove image")
      }.contentShape(Rectangle()).help(image.title)
        .onHover { value in withAnimation(.easeOut(duration: 0.1)) { hover = value } }
        .task(id: image.id) {
          guard let data = image.data, data.count <= OrcaChatImageRead.limit else { return }
          let decoded = await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
              return nil as CGImage?
            }
            let options: [CFString: CFTypeRef] = [
              kCGImageSourceCreateThumbnailFromImageAlways: kCFBooleanTrue,
              kCGImageSourceCreateThumbnailWithTransform: kCFBooleanTrue,
              kCGImageSourceThumbnailMaxPixelSize: 224 as CFNumber,
              kCGImageSourceShouldCacheImmediately: kCFBooleanTrue
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
          }.value
          if !Task.isCancelled { bitmap = decoded }
        }
    }

    private var badge: some View {
      Text(verbatim: "[Image #\(number)]").font(.system(size: 10, weight: .medium))
        .foregroundStyle(glass.primary).padding(.horizontal, 4).frame(height: 16).fixedSize()
    }
  }
}
