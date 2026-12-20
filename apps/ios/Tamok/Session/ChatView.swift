import SwiftUI
import TamokClient
import TamokProtocol

/// Shows the transcript and streaming reply. Untrusted message text is displayed verbatim.
/// Following the bottom resumes when the reader taps the down arrow (TAM-40).
struct ChatView: View {
  let entries: [TranscriptEntry]
  let hasTranscript: Bool
  /// Loading, loaded or unavailable (TAM-179); with `retryTranscript`, what the chat shows besides messages.
  var transcriptState: TranscriptBook.State = .loaded
  var retryTranscript: () -> Void = {}
  /// Optional pull-to-refresh action to ask the host for the latest transcript.
  var onRefresh: (() async -> Void)?
  /// "Load earlier messages" (TAM-179); `.exhausted` hides the control.
  var earlier: TranscriptBook.Earlier = .exhausted
  var loadEarlier: () -> Void = {}
  /// The live card's content, nil when it is not shown.
  let live: (tail: LiveScreenTail, identity: AgentIdentity)?
  /// The reply while it streams (TAM-44), shown in the live card instead of the screen lines.
  let reply: LiveReply?
  @Binding var follow: FollowBottom
  var shared: SessionReadingPosition?
  /// Thumbnails and previews of files the entries name (TAM-25); nil shows none.
  var previews: FilePreviewCache?
  var open: (FileReference) -> Void = { _ in }
  var dismissKeyboard: () -> Void = {}
  var outbox: [OutgoingMessage] = []
  var deliveredIDs: Set<String> = []
  var retry: (String) -> Void = { _ in }
  var dismiss: ((String) -> Void)?
  var questionCard: ApprovalCard?
  /// Send now on a message waiting in the agent's queue (TAM-184); nil when the agent cannot take it now.
  var sendNow: (() -> Void)?
  var speakingEntryId: String?
  var onSpeak: ((String, String) -> Void)?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.calendar) private var calendar
  @Environment(\.timeZone) private var timeZone
  @State private var today = Date.now
  /// Starts anchored to the bottom sentinel (see `ChatBottomAnchor`).
  @State private var position = ScrollPosition(id: ChatBottomAnchor.id, anchor: .bottom)
  @State private var userScrolling = false

  var body: some View {
    if entries.isEmpty, live == nil, questionCard == nil {
      TranscriptEmptyState(hasTranscript: hasTranscript, state: transcriptState, retry: retryTranscript)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
        .onTapGesture(perform: dismissKeyboard)
    } else {
      ScrollView {
        // Tool groups are sections whose headers stay pinned while their expanded content is on screen (TAM-155).
        // Keeping the bottom sentinel and `.scrollTargetLayout()` directly on the `LazyVStack` ensures
        // `scrollTo(id: ChatBottomAnchor.id)` materializes the real bottom rows instead of overshooting into blank space.
        LazyVStack(alignment: .leading, spacing: ToolGroupView.rowSpacing, pinnedViews: .sectionHeaders) {
          if earlier != .exhausted {
            LoadEarlierRow(state: earlier, load: loadEarlier)
          }
          ForEach(ConversationRow.group(entries, calendar: localCalendar)) { row in
            if let day = row.dayHeader {
              ChatDayHeader(day: day, today: today)
            }
            if let entry = row.entries.first {
              if entry.role == .tool {
                ToolGroupView(row: row, previews: previews, open: open) { id in
                  position.scrollTo(id: id, anchor: .top)
                }
              } else {
                TranscriptRow(
                  entry: entry,
                  previews: previews,
                  open: open,
                  outgoing: outbox.first { $0.id == entry.id },
                  delivered: deliveredIDs.contains(entry.id),
                  retry: retry,
                  dismiss: dismiss,
                  sendNow: entry.kind == .queued ? sendNow : nil,
                  isSpeaking: speakingEntryId == entry.id,
                  onSpeak: entry.role == .assistant && entry.kind == nil && onSpeak != nil
                    ? { onSpeak?(entry.id, entry.text) }
                    : nil
                )
                .id(row.id)
              }
            }
          }
          if let questionCard {
            questionCard.id(questionCard.permission.id)
          }
          if let live {
            LiveCardView(tail: live.tail, identity: live.identity, reply: reply)
              .id("live-card")
          }
          // Bottom sentinel inside LazyVStack: keeps exact bottom padding while forcing bottom-row materialization.
          Color.clear
            .frame(height: max(
              1,
              ChatBottomAnchor.bottomInset(showsToBottomButton: !follow.isFollowing) - ToolGroupView.rowSpacing
            ))
            .accessibilityHidden(true)
            .id(ChatBottomAnchor.id)
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .scrollTargetLayout()
      }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
        today = .now
      }
      .onAppear { today = .now }
      .chatRefreshable(onRefresh)
      .scrollPosition($position)
      .syncChatReadingPosition(
        shared: shared,
        entries: entries,
        calendar: localCalendar,
        follow: $follow,
        position: $position
      )
      .scrollDismissesKeyboard(.interactively)
      .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
      .defaultScrollAnchor(.bottom)
      .accessibilityIdentifier("transcript")
      .safeAreaInset(edge: .top) { TranscriptProblemBanner(state: transcriptState, retry: retryTranscript) }
      .onScrollPhaseChange { _, phase in
        if phase == .interacting {
          shared?.useChatPosition()
        }
        userScrolling = phase == .interacting || phase == .decelerating
        follow.userScrolling(userScrolling)
      }
      .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }, action: { old, new in
        if let shared {
          let range = Self.scrollableHeight(new) + new.contentInsets.top
          if range > 0 {
            shared.chatFraction = min(1, max(0, (new.contentOffset.y + new.contentInsets.top) / range))
          }
        }
        let layoutChanged = old.containerSize != new.containerSize || old.contentSize != new.contentSize
          || old.contentInsets != new.contentInsets
        follow.scrolled(distanceFromBottom: Self.distanceFromBottom(new), layoutChanged: layoutChanged)
        if ChatBottomAnchor.needsSnap(
          following: follow.snapsOnHeightChange,
          userScrolling: userScrolling,
          oldScrollableHeight: Self.scrollableHeight(old),
          newScrollableHeight: Self.scrollableHeight(new),
          distanceFromBottom: Self.distanceFromBottom(new)
        ) {
          snapToBottom(animated: false)
        }
      })
      .onChange(of: follow.isFollowing) { _, following in
        if following {
          snapToBottom(animated: !reduceMotion)
        }
      }
      // A sent message or a new reply is a new last row: while following, land on it both immediately and after
      // layout settles so composer shrink + keyboard inset changes cannot strand the viewport in blank space.
      .onChange(of: entries.last?.id) {
        if follow.isFollowing {
          snapToBottomAfterLayout()
        }
      }
      .onChange(of: outbox.count) {
        if follow.isFollowing {
          snapToBottomAfterLayout()
        }
      }
      .overlay(alignment: .bottomTrailing) {
        ZStack {
          if !follow.isFollowing {
            ChatToBottomButton {
              shared?.useChatPosition()
              follow.resume()
            }
            .padding(16)
            .transition(.scale.combined(with: .opacity))
            // After the transcript in accessibility order (TAM-170). The transcript runs under the floating bars,
            // and its bottom edge effect layers lie under the button; ordered first, the button lost accessibility
            // hit tests to them (XCTest's hittability, VoiceOver touch exploration), though taps reached it.
            .accessibilitySortPriority(-1)
          }
        }
        // Only the button animates. Animating the whole scroll view on this change also animated the bottom inset
        // and content height, which raced the lazy stack's own re-anchoring.
        .animation(reduceMotion ? nil : .snappy, value: follow.isFollowing)
      }
    }
  }

  private func snapToBottom(animated: Bool) {
    if animated {
      withAnimation(.snappy) { position.scrollTo(id: ChatBottomAnchor.id, anchor: .bottom) }
    } else {
      position.scrollTo(id: ChatBottomAnchor.id, anchor: .bottom)
    }
  }

  private func snapToBottomAfterLayout() {
    snapToBottom(animated: false)
    Task { @MainActor in
      await Task.yield()
      if follow.isFollowing, !userScrolling {
        snapToBottom(animated: false)
      }
    }
  }

  private var localCalendar: Calendar {
    var local = calendar
    local.timeZone = timeZone
    return local
  }

  /// How far the visible area's bottom is above the end of the content (negative while rubber-banding).
  private static func distanceFromBottom(_ geometry: ScrollGeometry) -> Double {
    geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height
      - geometry.contentOffset.y
  }

  /// Changes whenever the content or the visible area changes height (messages, live card, keyboard).
  private static func scrollableHeight(_ geometry: ScrollGeometry) -> Double {
    geometry.contentSize.height + geometry.contentInsets.bottom - geometry.containerSize.height
  }
}

private extension View {
  @ViewBuilder func chatRefreshable(_ action: (() async -> Void)?) -> some View {
    if let action {
      refreshable { await action() }
    } else {
      self
    }
  }
}
