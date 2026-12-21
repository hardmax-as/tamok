import SwiftUI
import TamokProtocol

/// The composer's files when one of them was tapped. A copy: sending or removing a file does not change what is open.
struct AttachmentPreview: Identifiable {
  let attachments: [PendingAttachment]
  /// The tapped file.
  let id: UUID
}

/// The files waiting in the composer, straight from the phone: nothing is uploaded to show them. Swipe between them.
struct AttachmentPreviewSheet: View {
  let preview: AttachmentPreview
  @Environment(\.dismiss) private var dismiss
  @State private var shown: UUID

  init(preview: AttachmentPreview) {
    self.preview = preview
    _shown = State(initialValue: preview.id)
  }

  private var index: Int {
    preview.attachments.firstIndex { $0.id == shown } ?? 0
  }

  var body: some View {
    NavigationStack {
      TabView(selection: $shown) {
        ForEach(preview.attachments) { attachment in
          FilePreviewContent(payload: attachment.payload(path: attachment.name))
            .tag(attachment.id)
        }
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      .background(Palette.page)
      .navigationTitle(Text(verbatim: preview.attachments[index].name))
      .navigationSubtitle(count)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
            .accessibilityIdentifier("attachment-preview-done")
        }
      }
    }
    .tint(Palette.ink)
  }

  private var count: String {
    preview.attachments.count > 1 ? "\(index + 1) of \(preview.attachments.count)" : ""
  }
}

extension EnvironmentValues {
  /// Opens the preview of the composer's file with this id (`attachmentPreviews`).
  @Entry var openAttachmentPreview: (UUID) -> Void = { _ in }
}

extension View {
  /// Shows the composer's files in a sheet that belongs to the whole screen, so it stays open when a prompt from the
  /// agent takes the composer's place.
  func attachmentPreviews(_ model: SessionDetailModel) -> some View {
    modifier(AttachmentPreviews(model: model))
  }
}

private struct AttachmentPreviews: ViewModifier {
  let model: SessionDetailModel
  @State private var preview: AttachmentPreview?
  /// The keyboard was up when the preview opened, so it comes back when the preview closes.
  @State private var restoresFocus = false

  func body(content: Content) -> some View {
    content
      .environment(\.openAttachmentPreview) { id in
        restoresFocus = model.composerFocused
        preview = AttachmentPreview(attachments: model.attachments, id: id)
      }
      .sheet(item: $preview) {
        // A prompt that arrived meanwhile has no field to focus.
        if restoresFocus, model.session?.pendingPermission == nil {
          model.composerFocused = true
        }
      } content: { preview in
        AttachmentPreviewSheet(preview: preview)
      }
  }
}
