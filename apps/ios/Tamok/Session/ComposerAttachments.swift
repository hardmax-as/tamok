import PhotosUI
import SwiftUI
import TamokClient
import TamokProtocol
import UniformTypeIdentifiers

/// The composer's "+" (TAM-25): photos, a camera shot or files. Picking only adds a chip; nothing leaves the
/// phone until Send.
struct AttachButton: View {
  @Bindable var model: SessionDetailModel
  @State private var showsTemplates = false
  @State private var showsPhotos = false
  @State private var showsFiles = false
  @State private var showsCamera = false
  @State private var photoItems: [PhotosPickerItem] = []

  var body: some View {
    Menu {
      if model.canCompose {
        attachmentOptions
          .disabled(model.isSending)
      }
      if model.currentKeyTarget != nil {
        Button("Quick keys", systemImage: "keyboard") { model.openKeys() }
          .disabled(model.currentKeyTarget == nil)
          .accessibilityIdentifier("composer-keys")
      }
    } label: {
      ComposerPlainGlyph(symbol: "plus")
    }
    .accessibilityLabel(model.canCompose ? "Attachments and templates" : "Quick keys")
    .accessibilityHint(model.currentKeyTarget != nil && model.canCompose ? "Includes quick keys" : "")
    .accessibilityIdentifier("composer-attach")
    .sheet(isPresented: $showsTemplates) {
      DraftTemplatePicker(draft: $model.draft, kind: .command)
    }
    .photosPicker(
      isPresented: $showsPhotos,
      selection: $photoItems,
      maxSelectionCount: WireLimits.maxAttachmentsPerMessage,
      matching: .images
    )
    .onChange(of: photoItems) { _, items in
      guard !items.isEmpty else { return }
      photoItems = []
      Task { await load(items) }
    }
    .fileImporter(
      isPresented: $showsFiles,
      allowedContentTypes: [.image, .pdf, .text, .json, .commaSeparatedText, .sourceCode],
      allowsMultipleSelection: true
    ) { result in
      if case let .success(urls) = result {
        urls.forEach(attachFile)
      }
    }
    .fullScreenCover(isPresented: $showsCamera) {
      CameraPicker { image in
        model.attachPhoto(image, name: "camera-\(Self.stamp()).jpg")
      }
      .ignoresSafeArea()
    }
  }

  @ViewBuilder private var attachmentOptions: some View {
    Button("Choose template", systemImage: "text.badge.plus") { showsTemplates = true }
      .accessibilityIdentifier("composer-templates")
    Divider()
    Button("Photo Library", systemImage: "photo.on.rectangle") { showsPhotos = true }
      .accessibilityIdentifier("attach-photos")
    if UIImagePickerController.isSourceTypeAvailable(.camera) {
      Button("Take Photo", systemImage: "camera") { showsCamera = true }
        .accessibilityIdentifier("attach-camera")
    }
    Button("Choose File", systemImage: "doc") { showsFiles = true }
      .accessibilityIdentifier("attach-file")
    #if DEBUG
      if ProcessInfo.processInfo.arguments.contains("-TamokSampleAttachment") {
        Button("Sample Image", systemImage: "photo") {
          model.attachPhoto(SampleAttachment.image(), name: "sample-photo.jpg")
        }
        .accessibilityIdentifier("attach-sample")
      }
    #endif
  }

  private func load(_ items: [PhotosPickerItem]) async {
    for (index, item) in items.enumerated() {
      guard let data = try? await item.loadTransferable(type: Data.self),
            let jpeg = await SessionDetailModel.downscaledPhotoJPEG(from: data)
      else {
        continue
      }
      model.attach(name: "photo-\(Self.stamp())-\(index + 1).jpg", data: jpeg)
    }
  }

  private func attachFile(_ url: URL) {
    let scoped = url.startAccessingSecurityScopedResource()
    defer {
      if scoped {
        url.stopAccessingSecurityScopedResource()
      }
    }
    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    guard size <= WireLimits.maxAttachmentBytes, let data = try? Data(contentsOf: url) else {
      model.errorMessage = AttachmentRules.tooLargeMessage
      return
    }
    model.attach(name: url.lastPathComponent, data: data)
  }

  private static func stamp() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HHmmss"
    return formatter.string(from: Date())
  }
}

/// Compact chips for the attached files, inside the composer above the field (TAM-155, TAM-161): a thumbnail or a
/// file glyph, a short name and ✕, in one row that scrolls sideways. The ⓘ at the end says what Send does with
/// them, instead of a line that is always shown.
struct AttachmentChips: View {
  @Bindable var model: SessionDetailModel
  var voice: VoiceModel?
  @Environment(\.openAttachmentPreview) private var openPreview
  @State private var showsNote = false

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      row
      destinations
    }
  }

  /// The full destination of every file saved in the repository, wrapped and never shortened, so two long names that
  /// differ in the middle can be told apart before Send.
  private var destinations: some View {
    ForEach(Array(model.attachments.enumerated()), id: \.element.id) { index, attachment in
      if let destination = attachment.repositoryDestination {
        Label {
          Text(verbatim: destination)
            .font(.mono(.caption2))
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "folder.fill").font(.system(size: 10))
        }
        .foregroundStyle(Palette.inkSecondary)
        .padding(.horizontal, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Saves \(attachment.name) to \(destination)")
        .accessibilityIdentifier("attachment-destination-\(index)")
      }
    }
  }

  private var row: some View {
    HStack(spacing: 0) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(Array(model.attachments.enumerated()), id: \.element.id) { index, attachment in
            chip(attachment, index: index)
          }
        }
      }
      Button {
        showsNote = true
      } label: {
        Image(systemName: "info.circle")
          .font(.system(size: 15))
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(ComposerView.attachmentNote(model.attachments.count))
      .accessibilityIdentifier("composer-attachment-info")
      .popover(isPresented: $showsNote) {
        Text(verbatim: ComposerView.attachmentNote(model.attachments.count))
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.ink)
          .fixedSize(horizontal: false, vertical: true)
          .frame(width: 260, alignment: .leading)
          .padding()
          .presentationCompactAdaptation(.popover)
          .accessibilityIdentifier("composer-attachment-note")
      }
    }
  }

  /// Saves the file in the session's folder instead of the host's own; the chip then shows the exact path.
  private func repositoryButton(_ attachment: PendingAttachment, index: Int) -> some View {
    Button {
      model.toggleRepository(attachment.id)
    } label: {
      Image(systemName: attachment.repositoryPath == nil ? "folder.badge.plus" : "folder.fill")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(attachment.repositoryPath == nil ? Palette.inkSecondary : Palette.ink)
        .frame(width: 28, height: 44)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(model.isSending)
    .accessibilityLabel("Save in the repository")
    .accessibilityValue(attachment.repositoryPath.map { "On, \($0)" } ?? "Off")
    .accessibilityIdentifier("attachment-repository-\(index)")
  }

  /// The thumbnail and the name. The buttons after it have their own places, so removing a file never opens it.
  private func previewButton(_ attachment: PendingAttachment, index: Int) -> some View {
    Button {
      // Nothing may listen or send by itself while the preview covers its controls.
      if voice?.handsFreeMode == true {
        voice?.pauseHandsFree()
      }
      openPreview(attachment.id)
    } label: {
      HStack(spacing: 6) {
        AttachmentThumbnail(attachment: attachment)
        Text(verbatim: attachment.repositoryPath ?? attachment.name)
          .font(.hanken(.caption, weight: .medium))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
          .truncationMode(.middle)
          .frame(maxWidth: 120, alignment: .leading)
      }
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(voice?.isDictating == true || voice?.isCountingDown == true)
    .accessibilityLabel("Preview \(attachment.name)")
    .accessibilityValue(attachment.repositoryPath ?? "")
    .accessibilityIdentifier("attachment-preview-\(index)")
  }

  private func chip(_ attachment: PendingAttachment, index: Int) -> some View {
    HStack(spacing: 0) {
      previewButton(attachment, index: index)
      if model.canSaveAttachmentsInRepository || attachment.repositoryTarget != nil {
        repositoryButton(attachment, index: index)
      }
      Button {
        model.removeAttachment(attachment.id)
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 20, height: 20)
          .background(Palette.hairline, in: .circle)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .disabled(model.isSending)
      .accessibilityLabel("Remove \(attachment.name)")
      .accessibilityIdentifier("attachment-remove-\(index)")
    }
    .padding(.leading, 4)
    .background {
      Capsule()
        .fill(Palette.page.opacity(0.9))
        .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
        .frame(height: 36)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(
      "\(attachment.name), \(ByteCountFormatter.string(fromByteCount: Int64(attachment.data.count), countStyle: .file))"
    )
    .accessibilityIdentifier("attachment-chip-\(index)")
  }
}

/// A small preview of a pending photo, or a file glyph. Decoded off the main thread once per attachment.
struct AttachmentThumbnail: View {
  let attachment: PendingAttachment
  @State private var image: UIImage?

  var body: some View {
    Group {
      if let image {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
      } else {
        Image(systemName: attachment.isImage ? "photo" : "doc")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
      }
    }
    .frame(width: 28, height: 28)
    .background(Palette.card, in: .rect(cornerRadius: 7))
    .clipShape(.rect(cornerRadius: 7))
    .accessibilityHidden(true)
    .task(id: attachment.id) {
      guard attachment.isImage else { return }
      image = await UIImage(data: attachment.data)?.byPreparingThumbnail(ofSize: CGSize(width: 84, height: 84))
    }
  }
}

/// The camera, for one photo.
struct CameraPicker: UIViewControllerRepresentable {
  let onImage: (UIImage) -> Void
  @Environment(\.dismiss) private var dismiss

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = .camera
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_: UIImagePickerController, context _: Context) {}

  func makeCoordinator() -> Coordinator {
    Coordinator(onImage: onImage, dismiss: { dismiss() })
  }

  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let onImage: (UIImage) -> Void
    let dismiss: () -> Void

    init(onImage: @escaping (UIImage) -> Void, dismiss: @escaping () -> Void) {
      self.onImage = onImage
      self.dismiss = dismiss
    }

    func imagePickerController(
      _: UIImagePickerController,
      didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
      if let image = info[.originalImage] as? UIImage {
        onImage(image)
      }
      dismiss()
    }

    func imagePickerControllerDidCancel(_: UIImagePickerController) {
      dismiss()
    }
  }
}

#if DEBUG
  /// A drawn photo for UI tests (`-TamokSampleAttachment`): the photo picker runs out of process.
  enum SampleAttachment {
    static func image() -> UIImage {
      UIGraphicsImageRenderer(size: CGSize(width: 320, height: 240)).image { context in
        UIColor(red: 0.85, green: 0.9, blue: 0.95, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        UIColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 150, width: 320, height: 90))
        UIColor.white.setFill()
        UIBezierPath(ovalIn: CGRect(x: 230, y: 30, width: 50, height: 50)).fill()
      }
    }
  }
#endif
