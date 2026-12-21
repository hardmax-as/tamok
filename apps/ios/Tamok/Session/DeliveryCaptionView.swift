import SwiftUI
import TamokProtocol

/// What the user can do about a message from its bubble, and whether the host can be reached to do it.
struct DeliveryActions {
  var isLive = true
  /// Another attempt can go out now: connected, nothing else being sent, no open prompt.
  var canSend = true
  var retry: (String) -> Void = { _ in }
  var sendAgain: (String) -> Void = { _ in }
  var dismiss: ((String) -> Void)?
}

extension DeliveryActions {
  init(_ model: SessionDetailModel) {
    self.init(
      isLive: model.isLive,
      canSend: model.canDeliverNow,
      retry: { id in Task { await model.retry(id) } },
      sendAgain: { id in Task { await model.sendAgain(id) } },
      dismiss: { id in model.dismissOutgoing(id) }
    )
  }
}

/// The outcome of a message in the user's terms. Every message ends as delivered, not sent, or impossible to confirm.
nonisolated enum DeliveryOutcome: Equatable {
  case sending
  case stillSending
  case waitingToSend
  case delivered
  /// A receipt lookup runs or is about to.
  case checking
  /// The lookup waits for the connection.
  case waitingToCheck
  case notSent
  /// Not sent because the agent's prompt changed first.
  case promptChanged
  case unknown

  @MainActor
  init(_ state: OutgoingMessage.State, message: OutgoingMessage?, isLive: Bool, now: Date) {
    switch state {
    case .sending where !isLive:
      self = .waitingToSend
    case .sending:
      let age = message.map { now.timeIntervalSince($0.sentAt) } ?? 0
      self = age >= OutgoingMessage.slowSendDelay ? .stillSending : .sending
    case .delivered:
      self = .delivered
    case .unconfirmed where message?.awaitsReceipt == true:
      self = isLive ? .checking : .waitingToCheck
    case .unconfirmed:
      self = .unknown
    case .failed:
      self = .notSent
    case .needsAttention:
      self = .promptChanged
    }
  }

  var title: String {
    switch self {
    case .sending: "Sending…"
    case .stillSending: "Still sending…"
    case .waitingToSend: "Waiting for connection…"
    case .delivered: "Delivered"
    case .checking: "Checking whether it arrived…"
    case .waitingToCheck: "Waiting for connection to check whether it arrived"
    case .notSent, .promptChanged: "Not sent"
    case .unknown: "Tamok can’t confirm this arrived"
    }
  }

  /// The symbol before the title; nil shows progress.
  var symbol: String? {
    switch self {
    case .sending, .stillSending, .checking: nil
    case .waitingToSend, .waitingToCheck: "wifi.slash"
    case .delivered: "checkmark"
    case .notSent, .promptChanged: "exclamationmark.circle.fill"
    case .unknown: "questionmark.circle.fill"
    }
  }

  var identifier: String {
    switch self {
    case .sending, .stillSending, .waitingToSend: "delivery-sending"
    case .delivered: "delivery-delivered"
    case .checking, .waitingToCheck: "delivery-checking"
    case .notSent, .promptChanged: "delivery-not-sent"
    case .unknown: "delivery-unknown"
    }
  }

  /// The user has to decide something.
  var isProblem: Bool {
    switch self {
    case .notSent, .promptChanged, .unknown: true
    default: false
    }
  }

  @MainActor var color: Color {
    switch self {
    case .notSent, .promptChanged: Palette.failed
    case .unknown: Palette.needsYou
    default: Palette.inkSecondary
    }
  }

  func detail(refusal: String?, isLive: Bool) -> String? {
    switch self {
    case .notSent:
      refusal ?? (isLive ? nil : "You can retry when the host is connected again.")
    case .promptChanged:
      refusal ?? "The agent’s prompt changed first. Review it before you send this."
    case .unknown:
      refusal ?? "Check the chat before you send it again."
    default:
      nil
    }
  }
}

/// Below a user bubble: whether the message reached the agent, and what to do when it did not. Failures carry an icon,
/// a colour and full-size buttons; a delivered message only gets a quiet confirmation.
struct DeliveryCaptionView: View {
  let entryID: String
  let delivery: OutgoingMessage.State
  let outgoing: OutgoingMessage?
  let alignment: TextAlignment
  let actions: DeliveryActions
  @State private var confirmingSendAgain = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.explicit(slowAt)) { _ in
      let outcome = DeliveryOutcome(delivery, message: outgoing, isLive: actions.isLive, now: .now)
      VStack(alignment: stackAlignment, spacing: 2) {
        status(outcome)
        buttons(outcome)
      }
      .onChange(of: outcome) { _, new in
        if new.isProblem {
          AccessibilityNotification.Announcement(new.title).post()
        }
      }
    }
    .alert("Send again?", isPresented: $confirmingSendAgain) {
      Button("Cancel", role: .cancel) {}
      Button("Send again") { actions.sendAgain(entryID) }
        .accessibilityIdentifier("delivery-send-again-confirm")
    } message: {
      Text("The first one may have arrived. The agent could get this message twice.")
    }
  }

  /// The one moment the caption changes by itself.
  private var slowAt: [Date] {
    guard delivery == .sending, let outgoing else { return [] }
    return [outgoing.sentAt.addingTimeInterval(OutgoingMessage.slowSendDelay)]
  }

  private var stackAlignment: HorizontalAlignment {
    alignment == .trailing ? .trailing : .leading
  }

  private func status(_ outcome: DeliveryOutcome) -> some View {
    VStack(alignment: stackAlignment, spacing: 2) {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        mark(outcome)
        Text(outcome.title)
      }
      .font(.hanken(outcome.isProblem ? .footnote : .caption, weight: outcome.isProblem ? .semibold : .medium))
      .foregroundStyle(outcome.color)
      if let detail = outcome.detail(refusal: outgoing?.receiptRefusal, isLive: actions.isLive) {
        Text(verbatim: detail)
          .font(.hanken(.caption))
          .foregroundStyle(Palette.inkSecondary)
      }
    }
    .multilineTextAlignment(alignment)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(outcome.identifier)
  }

  @ViewBuilder
  private func mark(_ outcome: DeliveryOutcome) -> some View {
    if let symbol = outcome.symbol {
      Image(systemName: symbol).accessibilityHidden(true)
    } else if reduceMotion {
      Image(systemName: "arrow.triangle.2.circlepath").accessibilityHidden(true)
    } else {
      ProgressView().controlSize(.mini).accessibilityHidden(true)
    }
  }

  @ViewBuilder
  private func buttons(_ outcome: DeliveryOutcome) -> some View {
    let dismiss = outcome.isProblem || outcome == .waitingToCheck ? actions.dismiss : nil
    if outcome == .notSent || outcome == .unknown || dismiss != nil {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { buttonRow(outcome, dismiss: dismiss) }
        VStack(alignment: stackAlignment, spacing: 0) { buttonRow(outcome, dismiss: dismiss) }
      }
    }
  }

  @ViewBuilder
  private func buttonRow(_ outcome: DeliveryOutcome, dismiss: ((String) -> Void)?) -> some View {
    if outcome == .notSent {
      DeliveryButton(title: "Retry", symbol: "arrow.clockwise") { actions.retry(entryID) }
        .disabled(!actions.canSend)
        .accessibilityLabel("Retry sending message")
        .accessibilityIdentifier("delivery-retry")
    } else if outcome == .unknown {
      DeliveryButton(title: "Send again", symbol: "arrow.clockwise") { confirmingSendAgain = true }
        .disabled(!actions.canSend)
        .accessibilityHint("Asks first. The agent could get this message twice.")
        .accessibilityIdentifier("delivery-send-again")
    }
    if let dismiss {
      DeliveryButton(title: "Dismiss") { dismiss(entryID) }
        .accessibilityLabel("Dismiss message")
        .accessibilityIdentifier("delivery-dismiss")
    }
  }
}

/// A glass capsule with a touch target of at least 44 × 44 points.
struct DeliveryButton: View {
  let title: LocalizedStringKey
  var symbol: String?
  let action: () -> Void
  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        if let symbol {
          Image(systemName: symbol).accessibilityHidden(true)
        }
        Text(title)
      }
      .font(.hanken(.footnote, weight: .semibold))
      .foregroundStyle(isEnabled ? Palette.ink : Palette.inkSecondary)
      .padding(.horizontal, 14)
      .padding(.vertical, 7)
      .controlGlass(Capsule(), rim: Palette.controlBorder, interactive: isEnabled)
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}

/// Settles sent messages as the transcript and the connection change.
struct DeliveryUpdates: ViewModifier {
  let model: SessionDetailModel

  func body(content: Content) -> some View {
    content
      .onChange(of: model.hostEntries, initial: true) { model.reconcile() }
      .onChange(of: model.store.liveID, initial: true) { model.resumeReceiptLookups() }
  }
}

/// Above the composer after Dismiss: the text is still there for the user who wants it back.
struct DismissedMessageBar: View {
  let model: SessionDetailModel

  var body: some View {
    if model.dismissedMessage != nil, model.mode == .chat {
      bar
    }
  }

  private var bar: some View {
    HStack(spacing: 4) {
      Text("Message dismissed")
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button("Undo", action: model.undoDismiss)
        .font(.hanken(.footnote, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
        .accessibilityHint("Shows the message in the chat again. Does not send it.")
        .accessibilityIdentifier("delivery-undo-dismiss")
      Button { model.dismissedMessage = nil } label: {
        Image(systemName: "xmark")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(Palette.inkSecondary)
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(.rect)
      }
      .accessibilityLabel("Close")
      .accessibilityIdentifier("delivery-undo-close")
    }
    .buttonStyle(.plain)
    .padding(.leading, 14)
    .cardBackground(radius: 12)
    .accessibilityElement(children: .contain)
  }
}
