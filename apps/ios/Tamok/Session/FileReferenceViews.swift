import SwiftUI
import TamokClient
import TamokProtocol

/// Files a transcript entry names (TAM-25): images as thumbnails, other files as chips. Tapping opens the
/// preview sheet. The host decides what may be read; a refused file shows as an unavailable chip.
struct FileReferenceStrip: View {
  let references: [FileReference]
  let previews: FilePreviewCache
  let open: (FileReference) -> Void

  var sizes: [String: Int] = [:]
  var refusals: [String: FilePreviewRefusal] = [:]
  var localFiles: [String: PendingAttachment] = [:]
  @AppStorage("showPreviewsInChat") private var showPreviews = true

  var body: some View {
    let images = showPreviews ? references.filter { $0.kind == .image && refusals[$0.path] == nil } : []
    let documents = showPreviews ? references.filter { $0.kind == .document || refusals[$0.path] != nil } : references
    VStack(alignment: .leading, spacing: 8) {
      if !images.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(images) { reference in
              ThumbnailView(reference: reference, previews: previews, open: open, local: localFiles[reference.path])
            }
          }
        }
        .scrollClipDisabled()
      }
      ForEach(documents) { reference in
        fileChip(reference)
      }
    }
  }

  private func fileChip(_ reference: FileReference) -> some View {
    let refusal = refusals[reference.path]
    let size = localFiles[reference.path]?.data.count ?? sizes[reference.path]
    let detail = refusal?.message ?? size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
    return Button {
      open(reference)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: refusal == nil ? "doc.text" : "eye.slash")
          .font(.system(size: 12, weight: .semibold))
        Text(verbatim: reference.name)
          .font(.hanken(.footnote, weight: .semibold))
          .lineLimit(1)
        if let detail {
          Text(verbatim: detail)
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
        }
        if refusal == nil {
          Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(Palette.inkTertiary)
        }
      }
      .foregroundStyle(Palette.ink)
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .cardBackground(radius: 10, border: Palette.controlBorder)
    }
    .buttonStyle(.plain)
    .disabled(refusal != nil)
    .accessibilityLabel(refusal == nil ? "Preview \(reference.name)" : "Unavailable, \(reference.name)")
    .accessibilityValue(detail ?? "")
    .accessibilityIdentifier("file-chip-\(reference.name)")
  }
}

/// Bounded in-memory cache of decoded chat thumbnails so synchronous snapshots and scrolled `LazyVStack` cells
/// never flash empty, while larger photos still decode strictly off `@MainActor`.
@MainActor
private final class DecodedThumbnailCache {
  static let shared = DecodedThumbnailCache()
  static let syncDecodeMaxBytes = 65536

  private let storage: NSCache<NSString, UIImage> = {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = 64
    cache.totalCostLimit = 8 * 1024 * 1024
    return cache
  }()

  func image(for key: String, data: Data) -> UIImage? {
    let cacheKey = key as NSString
    if let cached = storage.object(forKey: cacheKey) {
      return cached
    }
    guard data.count <= Self.syncDecodeMaxBytes, let decoded = UIImage(data: data) else {
      return nil
    }
    store(decoded, for: key)
    return decoded
  }

  func store(_ image: UIImage, for key: String) {
    let pixels = image.size.width * image.scale * image.size.height * image.scale
    storage.setObject(image, forKey: key as NSString, cost: max(1, Int(pixels * 4)))
  }
}

/// One image the transcript names, loaded once as a host-made thumbnail.
struct ThumbnailView: View {
  private struct DecodeKey: Equatable {
    let path: String
    let count: Int
    let prefix: Data
    let localId: UUID?

    var cacheKey: String {
      "\(path)|\(count)|\(prefix.base64EncodedString())|\(localId?.uuidString ?? "")"
    }
  }

  let reference: FileReference
  let previews: FilePreviewCache
  let open: (FileReference) -> Void

  var local: PendingAttachment?
  @State private var decodedImage: UIImage?
  @State private var failedDecode = false

  var body: some View {
    Button {
      open(reference)
    } label: {
      Group {
        switch state {
        case let .loaded(data):
          if let image = decodedImage ?? DecodedThumbnailCache.shared.image(for: decodeKey.cacheKey, data: data) {
            Image(uiImage: image)
              .resizable()
              .scaledToFill()
          } else if failedDecode {
            placeholder(symbol: "photo.badge.exclamationmark")
          } else {
            placeholder(symbol: nil)
          }
        case .failed:
          placeholder(symbol: "eye.slash")
        case .loading, nil:
          placeholder(symbol: nil)
        }
      }
      .frame(width: 180, height: 120)
      .clipShape(.rect(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.controlBorder, lineWidth: 1))
    }
    .buttonStyle(.plain)
    .task(id: reference.path) {
      if local == nil {
        await previews.loadThumbnail(reference.path)
      }
    }
    .task(id: decodeKey) {
      guard let data = loadedData else {
        decodedImage = nil
        failedDecode = false
        return
      }
      let key = decodeKey.cacheKey
      if let cached = DecodedThumbnailCache.shared.image(for: key, data: data) {
        decodedImage = cached
        failedDecode = false
        return
      }
      let image = await Self.decodeImage(data)
      guard !Task.isCancelled else { return }
      if let image {
        DecodedThumbnailCache.shared.store(image, for: key)
      }
      decodedImage = image
      failedDecode = image == nil
    }
    .accessibilityLabel("Image \(reference.name)")
    .accessibilityValue(stateLabel)
    .accessibilityIdentifier("file-thumbnail-\(reference.name)")
  }

  private var state: FilePreviewCache.State? {
    local.map { .loaded($0.data) } ?? previews.thumbnails[reference.path]
  }

  private var loadedData: Data? {
    if case let .loaded(data) = state {
      return data
    }
    return nil
  }

  private var decodeKey: DecodeKey {
    DecodeKey(
      path: reference.path,
      count: loadedData?.count ?? -1,
      prefix: loadedData.map { Data($0.prefix(16)) } ?? Data(),
      localId: local?.id
    )
  }

  @concurrent
  private nonisolated static func decodeImage(_ data: Data) async -> UIImage? {
    UIImage(data: data)
  }

  private var stateLabel: String {
    switch state {
    case .loaded: "Loaded"
    case .failed: "Unavailable"
    case .loading, nil: "Loading"
    }
  }

  private func placeholder(symbol: String?) -> some View {
    ZStack {
      Palette.card
      if let symbol {
        VStack(spacing: 4) {
          Image(systemName: symbol)
          Text(verbatim: reference.name)
            .font(.hanken(.caption2))
            .lineLimit(1)
        }
        .foregroundStyle(Palette.inkSecondary)
        .padding(8)
      } else {
        ProgressView()
      }
    }
  }
}

/// The preview sheet: an image at full size (pinch to zoom), or a text or Markdown file rendered read-only. Links
/// in Markdown are shown as text and never opened.
struct FilePreviewSheet: View {
  let reference: FileReference
  let previews: FilePreviewCache
  var localPayload: FilePayload?
  @Environment(\.dismiss) private var dismiss
  @State private var payload: FilePayload?
  @State private var decodedImage: UIImage?
  @State private var imageDecoded = false
  @State private var failure: String?
  @State private var zoom = 1.0

  var body: some View {
    NavigationStack {
      Group {
        if let payload {
          content(payload)
        } else if let failure {
          EmptyStateView(title: "Can't show this file", symbol: "eye.slash", message: failure)
            .accessibilityIdentifier("file-preview-error")
        } else {
          ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .background(Palette.page)
      .navigationTitle(Text(verbatim: payload?.name ?? reference.name))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("file-preview-done")
        }
      }
    }
    .accessibilityIdentifier("file-preview")
    .task {
      do {
        let loaded = if let localPayload {
          localPayload
        } else {
          try await previews.loadFile(reference.path)
        }
        payload = loaded
        if loaded.kind == .image {
          let image = await Self.decodeImage(loaded.data)
          guard !Task.isCancelled else { return }
          decodedImage = image
          imageDecoded = true
        }
      } catch {
        failure = (error as? ConnectionError)?.filePreviewMessage ?? "The file could not be read."
      }
    }
  }

  @concurrent
  private nonisolated static func decodeImage(_ data: Data) async -> UIImage? {
    UIImage(data: data)
  }

  @ViewBuilder
  private func content(_ payload: FilePayload) -> some View {
    switch payload.kind {
    case .image:
      if let decodedImage {
        ScrollView([.horizontal, .vertical]) {
          Image(uiImage: decodedImage)
            .resizable()
            .scaledToFit()
            .containerRelativeFrame(.horizontal) { width, _ in width * zoom }
            .gesture(MagnifyGesture().onChanged { zoom = min(max($0.magnification, 1), 6) })
        }
        .accessibilityIdentifier("file-preview-image")
      } else if !imageDecoded {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        EmptyStateView(title: "Can't show this image", symbol: "photo", message: "The image could not be decoded.")
      }
    case .markdown, .text:
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          text(payload)
            .font(payload.kind == .markdown ? .hanken(.body) : .mono(.caption))
            .foregroundStyle(Palette.ink)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
          if payload.truncated {
            Text("Only the first \(WireLimits.maxTextPreviewBytes / 1024) KB are shown.")
              .font(.hanken(.caption))
              .foregroundStyle(Palette.inkSecondary)
          }
        }
        .padding(16)
      }
      .accessibilityIdentifier("file-preview-text")
    case .pdf:
      PDFPreview(data: payload.data)
        .accessibilityIdentifier("file-preview-pdf")
    case .unknown:
      EmptyStateView(title: "No preview", symbol: "doc", message: "Tamok previews images, PDFs and text files.")
    }
  }

  private func text(_ payload: FilePayload) -> Text {
    // A preview cut at its byte limit may end inside a character: drop up to three bytes until it decodes.
    let string = (0 ... 3).lazy.compactMap { String(bytes: payload.data.dropLast($0), encoding: .utf8) }.first ?? ""
    guard payload.kind == .markdown else {
      return Text(verbatim: string)
    }
    return Text(MarkdownPreview.attributed(string))
  }
}

/// Markdown from an untrusted file, for reading only: inline styles and line breaks kept, links and images
/// turned into plain text so nothing in the file can be opened from the preview.
enum MarkdownPreview {
  static func attributed(_ markdown: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(
      allowsExtendedAttributes: false,
      interpretedSyntax: .inlineOnlyPreservingWhitespace,
      failurePolicy: .returnPartiallyParsedIfPossible
    )
    // Headings ("# Title") as bold lines: inline parsing keeps the file's own line breaks.
    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
      let hashes = line.prefix { $0 == "#" }.count
      guard (1 ... 6).contains(hashes), line.dropFirst(hashes).first == " " else { return String(line) }
      return "**" + line.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces) + "**"
    }
    guard var attributed = try? AttributedString(markdown: lines.joined(separator: "\n"), options: options) else {
      return AttributedString(markdown)
    }
    for run in attributed.runs where run.link != nil || run.imageURL != nil {
      attributed[run.range].link = nil
      attributed[run.range].imageURL = nil
    }
    return attributed
  }
}
