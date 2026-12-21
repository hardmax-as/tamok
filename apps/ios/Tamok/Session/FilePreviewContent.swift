import SwiftUI
import TamokClient
import TamokProtocol

/// One previewed file, read-only: an image (pinch to zoom, double-tap to zoom in and back), a PDF, text or Markdown.
struct FilePreviewContent: View {
  let payload: FilePayload
  @State private var decodedImage: UIImage?
  @State private var imageDecoded = false
  @State private var zoom = 1.0
  @State private var settledZoom = 1.0

  var body: some View {
    content
      .task(id: payload.path) {
        guard payload.kind == .image else { return }
        let image = await Self.decodeImage(payload.data)
        guard !Task.isCancelled else { return }
        decodedImage = image
        imageDecoded = true
      }
  }

  @concurrent
  private nonisolated static func decodeImage(_ data: Data) async -> UIImage? {
    UIImage(data: data)
  }

  @ViewBuilder private var content: some View {
    switch payload.kind {
    case .image:
      if let decodedImage {
        ScrollView([.horizontal, .vertical]) {
          Image(uiImage: decodedImage)
            .resizable()
            .scaledToFit()
            .containerRelativeFrame(.horizontal) { width, _ in width * zoom }
            .gesture(
              MagnifyGesture()
                .onChanged { zoom = min(max(settledZoom * $0.magnification, 1), 6) }
                .onEnded { _ in settledZoom = zoom }
            )
            .onTapGesture(count: 2) {
              zoom = zoom > 1 ? 1 : 2.5
              settledZoom = zoom
            }
        }
        // An image that fits does not scroll, so a sideways swipe can reach the next file.
        .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
        .accessibilityIdentifier("file-preview-image")
      } else if !imageDecoded {
        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        EmptyStateView(title: "Can't show this image", symbol: "photo", message: "The image could not be decoded.")
      }
    case .markdown, .text:
      if let string = Self.string(payload.data) {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            text(string)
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
      } else {
        noPreview
      }
    case .pdf:
      PDFPreview(data: payload.data)
        .accessibilityIdentifier("file-preview-pdf")
    case .unknown:
      noPreview
    }
  }

  private var noPreview: some View {
    EmptyStateView(title: "No preview", symbol: "doc", message: "Tamok previews images, PDFs and text files.")
  }

  /// A preview cut at its byte limit may end inside a character: drop up to three bytes until it decodes. Nil for a
  /// file that is not text.
  static func string(_ data: Data) -> String? {
    (0 ... 3).lazy.compactMap { String(bytes: data.dropLast($0), encoding: .utf8) }.first
  }

  private func text(_ string: String) -> Text {
    payload.kind == .markdown ? Text(MarkdownPreview.attributed(string)) : Text(verbatim: string)
  }
}
