import Foundation
import Observation
import SwiftUI
import TamokClient
import TamokProtocol

/// Chat and Terminal have different row heights and can retain different parts of a conversation.
enum SessionReadingAnchor: Equatable {
  case live
  case passage(text: String, fraction: Double)

  static func passage(_ line: String, fraction: Double) -> Self {
    .passage(text: normalize(line), fraction: min(1, max(0, fraction.isFinite ? fraction : 0)))
  }

  /// A repeated line maps to the occurrence nearest the original position.
  func index(in lines: [String]) -> Int? {
    guard !lines.isEmpty else { return nil }
    guard case let .passage(text, fraction) = self else { return lines.count - 1 }
    let fallback = Int((fraction * Double(lines.count - 1)).rounded())
    guard text.count >= 5 else { return fallback }
    var closest: Int?
    var exact: Int?
    for (index, line) in lines.enumerated() {
      let candidate = Self.normalize(line)
      guard candidate.count >= 5, candidate.contains(text) || text.contains(candidate) else { continue }
      if candidate == text, exact.map({ abs(index - fallback) < abs($0 - fallback) }) ?? true {
        exact = index
      }
      if closest.map({ abs(index - fallback) < abs($0 - fallback) }) ?? true {
        closest = index
      }
    }
    return exact ?? closest ?? fallback
  }

  private static func normalize(_ text: String) -> String {
    let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "›❯>•│┃"))
    return String(text.prefix(256)).trimmingCharacters(in: trim).split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
  }
}

@Observable
final class SessionReadingPosition {
  struct Transfer: Equatable {
    let id = UUID()
    let anchor: SessionReadingAnchor
  }

  @ObservationIgnored var chatLine = ""
  @ObservationIgnored var chatFraction = 1.0
  /// Keep the exact terminal viewport until the reader moves in Chat. Its nearest transcript row can be far away.
  @ObservationIgnored var terminalAnchor: SessionReadingAnchor?
  @ObservationIgnored private var readingPane = SessionDetailModel.Mode.chat
  private(set) var chat: Transfer?
  private(set) var terminal: Transfer?

  func switchPane(to pane: SessionDetailModel.Mode, following: Bool) {
    guard pane != .changes, pane != readingPane else { return }
    readingPane = pane
    if pane == .chat, let terminalAnchor {
      chat = Transfer(anchor: terminalAnchor)
    } else if pane == .terminal, terminalAnchor == nil {
      terminal = Transfer(anchor: following ? .live : .passage(chatLine, fraction: chatFraction))
    }
  }

  func useChatPosition() {
    terminalAnchor = nil
    chat = nil
  }

  func consumedTerminal(_ id: UUID) {
    if terminal?.id == id {
      terminal = nil
    }
  }

  func consumedChat(_ id: UUID) {
    if chat?.id == id {
      chat = nil
    }
  }

  func reset() {
    chatLine = ""
    chatFraction = 1
    terminalAnchor = nil
    chat = nil
    terminal = nil
  }
}

extension View {
  func syncChatReadingPosition(
    shared: SessionReadingPosition?,
    entries: [TranscriptEntry],
    calendar: Calendar,
    follow: Binding<FollowBottom>,
    position: Binding<ScrollPosition>
  ) -> some View {
    onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { ids in
      guard let shared, !ids.isEmpty else { return }
      let visible = Set(ids)
      if let first = entries.first(where: { visible.contains($0.id) }) {
        shared.chatLine = String(first.text.prefix(256))
      }
    }
    .onChange(of: shared?.chat, initial: true) { _, transfer in
      guard let transfer else { return }
      let anchor = transfer.anchor
      defer { shared?.consumedChat(transfer.id) }
      follow.wrappedValue.restore(following: anchor == .live)
      if anchor == .live {
        position.wrappedValue.scrollTo(id: ChatBottomAnchor.id, anchor: .bottom)
      } else {
        let rows = ConversationRow.group(entries, calendar: calendar)
        if let index = anchor.index(in: rows.map { $0.entries.first?.text ?? "" }) {
          position.wrappedValue.scrollTo(id: rows[index].id, anchor: .top)
        }
      }
    }
  }
}
