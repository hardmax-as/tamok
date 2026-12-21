import SwiftUI
import TamokClient
import TamokProtocol

/// The draft belongs to the session across Chat and Terminal. Send and Stop use the session's
/// existing delivery paths, including attachment upload and interrupt-and-send.
///
/// One Liquid Glass capsule floats over the transcript (TAM-161). Idle, it is one row: `+`, the agent's model, the
/// field and the buttons. While the user writes, the field takes the full width above that row
/// (`ComposerInputLayout`). Pending attachments, the upload status and the send preview sit inside the same glass,
/// above the field. The live typing line (TAM-133) is a
/// small glass pill just above it.
struct ComposerView: View {
  @Bindable var model: SessionDetailModel
  var voice: VoiceModel?
  var openVoice: () -> Void = {}
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// Half the height of the one-line composer, so it is a capsule at every text size.
  @ScaledMetric(relativeTo: .body) private var lineRadius = 24.0
  /// The draft's font size, to measure the placeholder for `ComposerInputLayout`.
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
    // The one move: the composer opens with the keyboard and closes when it has nothing left to hold.
    .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: writing)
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
        AttachmentChips(model: model, voice: voice)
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

  private var composerShape: ComposerShape {
    ComposerShape(maxRadius: expanded ? 24 : lineRadius + 2)
  }

  /// The user is writing, or left something to send. The one switch between the two layouts: how long the draft is
  /// and what the agent does never move anything.
  static func isWriting(focused: Bool, draft: String, hasAttachments: Bool) -> Bool {
    focused || !draft.isEmpty || hasAttachments
  }

  private var writing: Bool {
    Self.isWriting(focused: focused, draft: model.draft, hasAttachments: !model.attachments.isEmpty)
  }

  /// One row has no room for the accessibility text sizes, so they always get the expanded layout.
  private var expanded: Bool {
    writing || typeSize.isAccessibilitySize
  }

  private var inputRow: some View {
    ComposerInputLayout(
      expanded: expanded,
      modelOnOwnRow: typeSize.isAccessibilitySize,
      placeholderWidth: ComposerInputLayout.lineWidth(of: model.composerPlaceholder, fontSize: bodyFontSize),
      compactButtonsWidth: model.canInterrupt ? 88 : 44
    ) {
      draftField
        .accessibilitySortPriority(1)
      HStack(spacing: 0) {
        if model.canCompose || model.currentKeyTarget != nil {
          AttachButton(model: model)
        }
      }
      HStack(spacing: 0) {
        modelChip
      }
      // What joins while the composer opens moves with its group instead of waiting where the group ends up.
      .geometryGroup()
      buttons
        .frame(width: ComposerInputLayout.buttonsWidth, alignment: .trailing)
        .geometryGroup()
    }
  }

  /// Three fixed places from the trailing edge: Send or the microphone, the keyboard button, and Stop outermost, so it
  /// can come and go without moving the other two.
  private var buttons: some View {
    HStack(spacing: 0) {
      if model.canInterrupt {
        stopButton
      }
      if writing {
        ZStack {
          if focused {
            keyboardButton
          } else if showsSend, let voice, model.canCompose, !model.isSending {
            dictateButton(voice: voice)
          }
        }
        .frame(width: 44, height: 44)
      }
      ZStack {
        if showsSend {
          sendButton
        } else if let voice {
          dictateButton(voice: voice)
        } else {
          voiceButton
        }
      }
      .frame(width: 44, height: 44)
    }
  }

  private var keyboardButton: some View {
    Button { focused = false } label: {
      ComposerPlainGlyph(symbol: "keyboard.chevron.compact.down")
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Dismiss keyboard")
    .accessibilityIdentifier("composer-keyboard-done")
  }

  private var voiceButton: some View {
    Button(action: openVoice) {
      ComposerPlainGlyph(symbol: "mic.fill")
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Dictate")
    .accessibilityIdentifier("composer-voice")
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
        ModelPickerChip(session: session, compact: !expanded) { showsModelPicker = true }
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
    .frame(minHeight: 44)
    .padding(.leading, model.canCompose || model.currentKeyTarget != nil || typeSize.isAccessibilitySize ? 0 : 8)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(identity.name) model, " + name))
    .accessibilityIdentifier("session-model-chip")
  }

  private var provider: AgentIdentity? {
    guard let session = model.session else { return nil }
    let identity = AgentIdentity(session: session)
    switch identity.mark {
    case .claude, .codex, .opencode, .gemini, .pi, .kimi: return identity
    case .shell, .other: return nil
    }
  }

  private var readOnlyModel: String? {
    guard let session = model.session, session.source == "opencode" else { return nil }
    return AgentIdentity(session: session).model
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
