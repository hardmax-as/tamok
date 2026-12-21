import SwiftUI
import TamokClient
import TamokProtocol

/// The draft belongs to the session across Chat and Terminal. Send and Stop use the session's
/// existing delivery paths, including attachment upload and interrupt-and-send.
///
/// One Liquid Glass capsule floats over the transcript (TAM-161): `+` and the agent's model on the left, the field,
/// then Stop while the agent works and Send once there is something to send. Pending attachments, the upload
/// status and the send preview sit inside the same glass, above the field. The live typing line (TAM-133) is a
/// small glass pill just above it.
struct ComposerView: View {
  @Bindable var model: SessionDetailModel
  var voice: VoiceModel?
  var openVoice: () -> Void = {}
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Half the height of the one-line composer, so it is a capsule at every text size.
  @ScaledMetric(relativeTo: .body) private var lineRadius = 24.0
  /// One line of the field's body text, so the glyph buttons line up with its last line at every text size. A
  /// multi-line text field reports no line baselines to the layout, so the line is measured from its bottom.
  @ScaledMetric(relativeTo: .body) private var lineHeight = 23.0
  /// Scaled point size of the body draft font for off-view single-line width estimation in `ComposerInputLayout`.
  @ScaledMetric(relativeTo: .body) private var bodyFontSize = 17.0
  @State private var showsModelPicker = false
  @FocusState private var focused: Bool

  var body: some View {
    GlassEffectContainer(spacing: 6) {
      VStack(alignment: .leading, spacing: 6) {
        if let voice, let error = voice.message {
          VoiceErrorBanner(message: error, dismiss: voice.dismissMessage)
        }
        if let voice, let notice = voice.autoSendNotice, voice.message == nil {
          VoiceAutoSendNoticeBanner(message: notice, dismiss: voice.dismissMessage)
        }
        if let voice, voice.handsFreeMode {
          HandsFreeStatusBanner(voice: voice)
        }
        if let voice, voice.isReadingAloud {
          ReadAloudBanner(voice: voice)
        }
        if model.liveTypingStatus != .off {
          LiveTypingIndicator(status: model.liveTypingStatus)
        }
        capsule
      }
    }
    .animation(reduceMotion ? nil : .snappy, value: model.hasDraftToSend)
    .animation(reduceMotion ? nil : .snappy, value: model.canInterrupt)
    .animation(reduceMotion ? nil : .snappy, value: voice?.isDictating == true)
    .animation(reduceMotion ? nil : .snappy, value: voice?.isCountingDown == true)
    .animation(reduceMotion ? nil : .snappy, value: voice?.handsFreeMode == true)
    .animation(reduceMotion ? nil : .snappy, value: voice?.isReadingAloud == true)
    .sheet(isPresented: $showsModelPicker) {
      ModelPickerSheet(sessionId: model.sessionId, store: model.store, client: model.client)
    }
  }

  private var capsule: some View {
    VStack(alignment: .leading, spacing: 0) {
      // In Chat the message's own bubble shows this.
      if model.mode != .chat, let status = model.uploadStatus {
        Text(verbatim: status)
          .font(.hanken(.caption2, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .padding(.horizontal, 14)
          .padding(.top, 8)
          .accessibilityIdentifier("composer-upload-status")
      }
      if !model.attachments.isEmpty {
        AttachmentChips(model: model)
          .padding(.horizontal, 6)
          .padding(.top, 4)
      }
      if let outgoing = model.outgoingText, SendPreview.needsPreview(outgoing) {
        SendPreview(text: outgoing, canInterrupt: model.canInterrupt)
          .padding(.horizontal, 14)
      }
      if let voice, voice.isDictating || voice.isCountingDown {
        if !model.draft.isEmpty {
          Text(verbatim: model.draft)
            .font(.hanken(.body))
            .foregroundStyle(Palette.ink)
            .lineLimit(1 ... 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .accessibilityIdentifier("dictation-live-draft")
        }
        if voice.isCountingDown {
          AutoSendCountdownBar(voice: voice)
        } else {
          InlineDictationBar(voice: voice)
        }
      } else {
        if modelAboveField {
          HStack(spacing: 4) { modelChip }
            .padding(.horizontal, 10)
        }
        inputRow
      }
      if !model.canCompose {
        Text(model.readOnlyHint)
          .font(.hanken(.caption))
          .foregroundStyle(Palette.inkSecondary)
          .padding(.horizontal, 14)
          .padding(.bottom, 10)
      }
    }
    .padding(2)
    .contentShape(composerShape)
    .controlGlass(composerShape, rim: Palette.controlBorder)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("session-composer")
  }

  private var singleLineFieldHeight: CGFloat {
    max(44, lineHeight + Self.fieldPadding * 2)
  }

  private var composerShape: ComposerShape {
    ComposerShape(maxRadius: typeSize.isAccessibilitySize || model.draft.contains("\n") ? 24 : lineRadius + 2)
  }

  private var inputRow: some View {
    ComposerInputLayout(
      forceStacked: typeSize.isAccessibilitySize || model.draft.contains("\n"),
      singleLineHeight: singleLineFieldHeight,
      hasLeadingGlyphs: hasLeadingGlyphs,
      estimatedSingleLineWidth: ComposerInputLayout.estimatedSingleLineWidth(
        for: model.draft, fontSize: bodyFontSize
      )
    ) {
      HStack(spacing: 0) {
        leadingControls
      }
      draftField
      HStack(spacing: 0) {
        trailingControls
      }
    }
  }

  @ViewBuilder private var leadingControls: some View {
    if model.canCompose || model.currentKeyTarget != nil {
      AttachButton(model: model)
    }
    if !modelAboveField {
      modelChip
    }
  }

  @ViewBuilder private var trailingControls: some View {
    if focused {
      Button { focused = false } label: {
        ComposerPlainGlyph(symbol: "keyboard.chevron.compact.down")
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Dismiss keyboard")
      .accessibilityIdentifier("composer-keyboard-done")
    }
    if model.canInterrupt {
      stopButton
    }
    if showsSend {
      if let voice, !focused, model.canCompose, !model.isSending {
        dictateButton(voice: voice)
      }
      sendButton
    } else if let voice {
      dictateButton(voice: voice)
    } else {
      Button(action: openVoice) {
        ComposerPlainGlyph(symbol: "mic.fill")
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Dictate")
      .accessibilityIdentifier("composer-voice")
    }
  }

  @ViewBuilder private var modelChip: some View {
    if let session = model.session, let identity = provider {
      if ModelChange.models(for: session.agent).isEmpty {
        if let name = readOnlyModel {
          readOnlyModelChip(identity: identity, name: name)
        } else {
          AgentMarkImage(mark: identity.mark, installed: model.store.agentMarks[identity.mark])
            .dynamicTypeSize(...DynamicTypeSize.large)
            .frame(width: 36, height: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(identity.name)
            .accessibilityAddTraits(.isImage)
        }
      } else {
        ModelPickerChip(session: session) { showsModelPicker = true }
          .frame(maxWidth: modelAboveField ? nil : 116, alignment: .leading)
      }
    } else if let session = model.session, let name = readOnlyModel {
      readOnlyModelChip(identity: AgentIdentity(session: session), name: name)
    }
  }

  private func readOnlyModelChip(identity: AgentIdentity, name: String) -> some View {
    HStack(spacing: 5) {
      AgentMarkImage(mark: identity.mark, installed: model.store.agentMarks[identity.mark])
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityHidden(true)
      Text(verbatim: name)
        .font(.hanken(.caption, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        .truncationMode(.middle)
        .fixedSize(horizontal: false, vertical: typeSize.isAccessibilitySize)
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(Palette.card, in: .capsule)
    .frame(maxWidth: modelAboveField ? nil : 164, alignment: .leading)
    .frame(minHeight: modelAboveField ? 32 : 44)
    .padding(.leading, model.canCompose || model.currentKeyTarget != nil || modelAboveField ? 0 : 8)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(identity.name) model, " + name))
    .accessibilityIdentifier("session-model-chip")
  }

  /// Working sessions reserve the input row for the draft, Stop and Send beside the Voice button.
  private var modelAboveField: Bool {
    typeSize.isAccessibilitySize || model.canInterrupt
  }

  private var provider: AgentIdentity? {
    guard let session = model.session else { return nil }
    let identity = AgentIdentity(session: session)
    switch identity.mark {
    case .claude, .codex, .opencode, .gemini, .pi: return identity
    case .shell, .other: return nil
    }
  }

  private var readOnlyModel: String? {
    guard let session = model.session, session.source == "opencode" else { return nil }
    return AgentIdentity(session: session).model
  }

  private var hasLeadingGlyphs: Bool {
    model.canCompose || model.currentKeyTarget != nil || provider != nil || readOnlyModel != nil
  }

  private var showsSend: Bool {
    model.hasDraftToSend || model.isSending
  }
}

extension ComposerView {
  private var draftField: some View {
    ZStack(alignment: .leading) {
      if typeSize.isAccessibilitySize, model.draft.isEmpty {
        Text(verbatim: model.composerPlaceholder)
          .font(.hanken(.body))
          .foregroundStyle(Palette.inputPrompt)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.vertical, Self.fieldPadding)
          .accessibilityHidden(true)
          .allowsHitTesting(false)
      }
      editor
    }
  }

  private var editor: some View {
    // Only the user's own edits go through `editDraft`, which mirrors them live (TAM-133). Return adds a line break
    // to the draft; it is never typed into the terminal and never sends.
    let fieldPadding = Self.fieldPadding
    let currentLineHeight = lineHeight
    return TextField(
      model.composerPlaceholder,
      text: Binding(get: { model.draft }, set: { model.editDraft($0) }),
      prompt: typeSize.isAccessibilitySize
        ? Text("")
        : Text(model.composerPlaceholder).foregroundStyle(Palette.inputPrompt),
      axis: .vertical
    )
    .textFieldStyle(.plain)
    .font(.hanken(.body))
    .foregroundStyle(Palette.ink)
    .lineLimit(1 ... (typeSize.isAccessibilitySize ? 3 : 6))
    .padding(.vertical, fieldPadding)
    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    .alignmentGuide(.composerLine) { $0.height - fieldPadding - currentLineHeight / 2 }
    .focused($focused)
    .disabled(!model.canCompose)
    .accessibilityIdentifier("composer-field")
    .onChange(of: focused) { _, isFocused in
      model.composerFocused = isFocused
      if isFocused, voice?.isDictating == true {
        // Yield the microphone cleanly if the user taps into the field (for example to use Wispr Flow).
        voice?.confirmDictation()
      }
    }
    .onChange(of: model.composerFocused) { _, isFocused in focused = isFocused }
  }

  private func dictateButton(voice: VoiceModel) -> some View {
    Button {
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      focused = false
      voice.startDictation()
    } label: {
      ComposerPlainGlyph(symbol: "mic.fill")
    }
    .buttonStyle(.plain)
    .disabled(!model.canCompose)
    .accessibilityLabel("Dictate")
    .accessibilityHint("Starts live on-device dictation into your draft")
    .accessibilityIdentifier("composer-voice")
  }

  private var stopButton: some View {
    Button {
      Task { await model.stop() }
    } label: {
      ComposerRoundGlyph(symbol: "stop.fill", fill: Palette.failed)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(model.outgoingText == nil ? "Stop the agent" : "Stop the agent and send")
    .accessibilityIdentifier("composer-stop")
    .transition(.scale.combined(with: .opacity))
  }

  private var sendButton: some View {
    Button {
      voice?.interrupt()
      Task { await model.send() }
    } label: {
      ComposerRoundGlyph(symbol: model.isSending ? "ellipsis" : "arrow.up", fill: Palette.ink, dimmed: !model.canSend)
    }
    .buttonStyle(.plain)
    .disabled(!model.canSend)
    .accessibilityLabel("Send")
    .accessibilityIdentifier("composer-send")
    .transition(.scale.combined(with: .opacity))
  }

  private nonisolated static let fieldPadding: CGFloat = 10

  /// What Send does with the attached files.
  static func attachmentNote(_ count: Int) -> String {
    count == 1
      ? "Send uploads the file to the Mac and adds its path to your message."
      : "Send uploads \(count) files to the Mac and adds their paths to your message."
  }
}

extension VerticalAlignment {
  /// The middle of the composer field's last line; the glyph buttons are centred on it (TAM-161).
  private nonisolated enum ComposerLine: AlignmentID {
    static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
      dimensions[VerticalAlignment.center]
    }
  }

  nonisolated static let composerLine = VerticalAlignment(ComposerLine.self)
}
