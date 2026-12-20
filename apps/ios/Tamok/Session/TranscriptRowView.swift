import SwiftUI
import TamokClient
import TamokProtocol

struct TranscriptRow: View {
  let entry: TranscriptEntry
  var previews: FilePreviewCache?
  var open: (FileReference) -> Void = { _ in }
  var outgoing: OutgoingMessage?
  var delivered = false
  var retry: (String) -> Void = { _ in }
  var dismiss: ((String) -> Void)?
  var sendNow: (() -> Void)?
  var isSpeaking = false
  var onSpeak: (() -> Void)?
  @Environment(\.locale) private var locale
  @Environment(\.calendar) private var calendar
  @Environment(\.timeZone) private var timeZone

  init(
    entry: TranscriptEntry,
    previews: FilePreviewCache? = nil,
    open: @escaping (FileReference) -> Void = { _ in },
    outgoing: OutgoingMessage? = nil,
    delivered: Bool = false,
    retry: @escaping (String) -> Void = { _ in },
    dismiss: ((String) -> Void)? = nil,
    sendNow: (() -> Void)? = nil,
    isSpeaking: Bool = false,
    onSpeak: (() -> Void)? = nil
  ) {
    self.entry = entry
    self.previews = previews
    self.open = open
    self.outgoing = outgoing
    self.delivered = delivered
    self.retry = retry
    self.dismiss = dismiss
    self.sendNow = sendNow
    self.isSpeaking = isSpeaking
    self.onSpeak = onSpeak
  }

  var body: some View {
    let references = FileReferences.references(in: entry)
    let time = messageTime
    VStack(alignment: entry.role == .user ? .trailing : .leading, spacing: 8) {
      content(time: time)
      if time != nil || (entry.role == .assistant && onSpeak != nil) {
        HStack(spacing: 12) {
          if let time {
            Text(verbatim: time.caption)
              .font(.hanken(entry.role == .user ? .caption2 : .caption))
              .foregroundStyle(Palette.inkSecondary)
              .accessibilityLabel(Text(verbatim: time.spoken))
              .accessibilityHidden(hasMessageText)
          }
          if entry.role == .assistant, let onSpeak {
            Button(action: onSpeak) {
              Image(systemName: isSpeaking ? "stop.circle.fill" : "speaker.wave.2")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isSpeaking ? Palette.working : Palette.inkSecondary)
                .frame(minWidth: 28, minHeight: 24)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSpeaking ? "Stop reading" : "Read aloud")
            .accessibilityIdentifier("speak-message-\(entry.id)")
          }
          if entry.role == .assistant {
            Button {
              UIPasteboard.general.string = entry.text
            } label: {
              Image(systemName: "doc.on.doc")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
                .frame(minWidth: 28, minHeight: 24)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy message")
            .accessibilityIdentifier("copy-message-\(entry.id)")
            Spacer(minLength: 0)
          }
        }
        .contentShape(.rect)
        .contextMenu { wholeMessageMenu(time: time) }
        .padding(.leading, entry.role == .assistant ? 18 : 0)
      }
      // A queued message says where it is itself (TAM-184).
      if entry.kind != .queued, let delivery = outgoing?.state ?? (delivered ? .delivered : nil) {
        DeliveryCaptionView(
          entryID: entry.id,
          delivery: delivery,
          outgoing: outgoing,
          alignment: captionAlignment,
          retry: retry,
          dismiss: dismiss
        )
      }
      if entry.kind != .queued, let outgoing, outgoing.state == .delivered, let dismiss {
        DeliveredDismissButton(entryID: entry.id, outgoing: outgoing, dismiss: dismiss)
      }
      if entry.role != .user, let previews, !references.isEmpty {
        FileReferenceStrip(
          references: references, previews: previews, open: open,
          sizes: entry.fileSizes ?? [:], refusals: entry.fileRefusals ?? [:]
        )
        .padding(.leading, entry.role == .assistant ? 18 : 0)
      }
    }
    .frame(maxWidth: .infinity, alignment: entry.role == .user ? .trailing : .leading)
  }

  /// A caption that wraps at large text sizes stays aligned under the bubble.
  private var captionAlignment: TextAlignment {
    entry.role == .user ? .trailing : .leading
  }

  private var messageTime: ChatMessageTime? {
    guard outgoing == nil || outgoing?.state == .delivered else { return nil }
    return ChatMessageTime(entry: entry, locale: locale, calendar: calendar, timeZone: timeZone)
  }

  private var userCaption: String {
    if previews == nil {
      return entry.text
    }
    return outgoing?.draft ?? FileReferences.sentAttachments(in: entry.text).caption
  }

  private var hasMessageText: Bool {
    entry.role == .assistant || !userCaption.isEmpty
  }

  @ViewBuilder
  private func content(time: ChatMessageTime?) -> some View {
    switch entry.role {
    case .user:
      userMessage(time: time)
    case .assistant:
      assistantMessage(time: time)
    case .tool:
      EmptyView()
    case .system:
      switch entry.kind {
      case .compactionSummary:
        CollapsedTranscriptNote(
          id: entry.id,
          text: entry.text,
          icon: "arrow.triangle.2.circlepath",
          title: "Conversation was compacted",
          action: "summary"
        )
      case .peerMessage:
        CollapsedTranscriptNote(
          id: entry.id,
          text: entry.text,
          icon: "bubble.left.and.text.bubble.right",
          title: "Message from another session",
          action: "message"
        )
      case .queued, nil:
        Text(verbatim: entry.text)
          .font(.hanken(.caption, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
          .accessibilityIdentifier("transcript-system-\(entry.id)")
      }
    }
  }
}

extension TranscriptRow {
  @ViewBuilder
  private func wholeMessageMenu(time: ChatMessageTime?) -> some View {
    if entry.role == .assistant, let onSpeak {
      Button(
        isSpeaking ? "Stop reading" : "Read aloud",
        systemImage: isSpeaking ? "stop.circle" : "speaker.wave.2",
        action: onSpeak
      )
    }
    let copyText = entry.role == .user ? userCaption : entry.text
    if !copyText.isEmpty {
      Button("Copy message", systemImage: "doc.on.doc") {
        UIPasteboard.general.string = copyText
      }
    }
    if let time {
      Section {
        Button("Copy date and time", systemImage: "clock") {
          UIPasteboard.general.string = time.full
        }
      } header: {
        Text(verbatim: time.full)
      }
    }
  }

  @ViewBuilder
  private func wholeMessagePreview() -> some View {
    let previewText = entry.role == .user ? userCaption : entry.text
    Text(verbatim: previewText.isEmpty ? "Message" : String(previewText.prefix(280)))
      .font(.hanken(.body))
      .foregroundStyle(Palette.ink)
      .multilineTextAlignment(.leading)
      .lineLimit(6)
      .padding(14)
      .frame(maxWidth: 300, alignment: .leading)
      .background(Palette.card)
  }

  private func assistantMessage(time: ChatMessageTime?) -> some View {
    HStack(alignment: .top, spacing: 6) {
      // Hold beside the text (the left gutter) for whole-message actions; hold directly on text to select words.
      VStack(spacing: 0) {
        Circle()
          .fill(Palette.ink)
          .frame(width: 8, height: 8)
          .padding(.top, 7)
          .accessibilityHidden(true)
        Spacer(minLength: 0)
      }
      .frame(width: 14)
      .frame(maxHeight: .infinity)
      .contentShape(.rect)
      .contextMenu { wholeMessageMenu(time: time) } preview: { wholeMessagePreview() }
      // Markdown structure and code blocks with native UIKit partial text selection.
      AssistantMarkdownView(text: entry.text)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityValue(Text(verbatim: time?.spoken ?? ""))
        .accessibilityIdentifier("transcript-assistant-\(entry.id)")
    }
    .fixedSize(horizontal: false, vertical: true)
  }

  var userReferences: [FileReference] {
    let files = FileReferences.references(in: entry)
    let embedded = (entry.userImageIDs ?? []).prefix(WireLimits.maxAttachmentsPerMessage)
      .filter { $0.wholeMatch(of: /image:[0-9a-f]{64}/) != nil }
      .map { FileReference(path: $0, kind: .image) }
    var seen = Set<String>()
    return (embedded + files).filter { seen.insert($0.path).inserted }
  }

  private func userMessage(time: ChatMessageTime?) -> some View {
    HStack(spacing: 0) {
      // Hold the empty space beside the bubble for whole-message actions; hold text inside to select words.
      Color.clear
        .frame(minWidth: 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .contextMenu { wholeMessageMenu(time: time) } preview: { wholeMessagePreview() }
      VStack(alignment: .trailing, spacing: 2) {
        let local = outgoing?.localFiles ?? [:]
        let references = local.isEmpty ? userReferences : outgoing?.localReferences ?? []
        let caption = userCaption
        VStack(alignment: .trailing, spacing: 8) {
          if !caption.isEmpty {
            SelectableTextView(
              plain: caption,
              style: .body,
              size: 17,
              weight: .regular,
              color: Palette.Token.ink.uiColor,
              expandsWidth: false,
              accessibilityIdentifier: "transcript-user-\(entry.id)",
              accessibilityValue: time?.spoken ?? ""
            )
          }
          if let previews, !references.isEmpty {
            FileReferenceStrip(
              references: references,
              previews: previews,
              open: open,
              sizes: entry.fileSizes ?? [:],
              refusals: entry.fileRefusals ?? [:],
              localFiles: local
            )
            .clipped()
          }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Palette.bubble, in: .rect(cornerRadius: 20))
        .clipShape(.rect(cornerRadius: 20))
        if entry.kind == .queued {
          QueuedLabel(sendNow: sendNow)
        }
      }
      .layoutPriority(1)
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}
