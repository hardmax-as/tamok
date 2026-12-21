import SwiftUI
import TamokProtocol

/// What the user can do about a message from its bubble, and whether the host can be reached to do it.
struct DeliveryActions {
  var isLive = true
  /// Another attempt can go out now: connected, nothing else being sent, no open prompt.
  var canSend = true
  /// Edit moves the message to the composer, which gives way to `UpdateRequiredBar` while an update is required.
  var canEdit = true
  var retry: (String) -> Void = { _ in }
  var sendAgain: (String) -> Void = { _ in }
  var edit: (String) -> Void = { _ in }
  var dismiss: ((String) -> Void)?
}

extension DeliveryActions {
  init(_ model: SessionDetailModel) {
    self.init(
      isLive: model.isLive,
      canSend: model.canDeliverNow,
      canEdit: model.requiredUpdate == nil,
      retry: { id in Task { await model.retry(id) } },
      sendAgain: { id in Task { await model.sendAgain(id) } },
      edit: { id in model.editOutgoing(id) },
      dismiss: { id in model.dismissOutgoing(id) }
    )
  }
}

/// The outcome of a message in the user's terms. Every message ends as delivered, not sent, or impossible to confirm.
nonisolated enum DeliveryOutcome: Equatable {
  case sending
  /// "Uploading 2 of 4…"
  case uploading(String)
  case stillSending
  case waitingToSend
  case delivered
  /// A receipt lookup runs or is about to.
  case checking
  /// The lookup waits for the connection.
  case waitingToCheck
  case notSent
  case unknown

  @MainActor
  init(_ state: OutgoingMessage.State, message: OutgoingMessage?, isLive: Bool, now: Date) {
    switch state {
    case .sending where !isLive:
      self = .waitingToSend
    case .sending where message?.upload != nil:
      self = .uploading(message?.upload?.status ?? "")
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
    }
  }

  var title: String {
    switch self {
    case .sending: "Sending…"
    case let .uploading(status): status
    case .stillSending: "Still sending…"
    case .waitingToSend: "Waiting for connection…"
    case .delivered: "Delivered"
    case .checking: "Checking whether it arrived…"
    case .waitingToCheck: "Waiting for connection to check whether it arrived"
    case .notSent: "Not sent"
    case .unknown: "Tamok can’t confirm this arrived"
    }
  }

  /// Something happens right now, so the symbol pulses.
  var isWorking: Bool {
    switch self {
    case .sending, .uploading, .stillSending, .checking: true
    default: false
    }
  }

  /// The symbol before the title.
  var symbol: String {
    switch self {
    case .sending, .uploading, .stillSending: "arrow.up.circle.fill"
    case .checking: "arrow.triangle.2.circlepath"
    case .waitingToSend, .waitingToCheck: "wifi.slash"
    case .delivered: "checkmark"
    case .notSent: "exclamationmark.circle.fill"
    case .unknown: "questionmark.circle.fill"
    }
  }

  var identifier: String {
    switch self {
    case .sending, .uploading, .stillSending, .waitingToSend: "delivery-sending"
    case .delivered: "delivery-delivered"
    case .checking, .waitingToCheck: "delivery-checking"
    case .notSent: "delivery-not-sent"
    case .unknown: "delivery-unknown"
    }
  }

  /// The user has to decide something.
  var isProblem: Bool {
    switch self {
    case .notSent, .unknown: true
    default: false
    }
  }

  @MainActor var color: Color {
    switch self {
    case .notSent: Palette.failed
    case .unknown: Palette.needsYou
    default: Palette.inkSecondary
    }
  }

  func detail(refusal: String?, isLive: Bool) -> String? {
    switch self {
    case .notSent:
      refusal ?? (isLive ? nil : "You can retry when the host is connected again.")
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
      if case .uploading = outcome, let fraction = outgoing?.upload?.fraction {
        ProgressView(value: min(max(fraction, 0), 1))
          .tint(Palette.inkSecondary)
          .frame(width: 140)
          .accessibilityHidden(true)
      }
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

  /// The pulse is a system symbol effect: it ends with the state, and iOS stops it while the row is off screen.
  private func mark(_ outcome: DeliveryOutcome) -> some View {
    Image(systemName: outcome.symbol)
      .symbolEffect(.pulse, options: .repeat(.continuous), isActive: outcome.isWorking && !reduceMotion)
      .accessibilityHidden(true)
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
      DeliveryButton(title: "Edit", symbol: "pencil") { actions.edit(entryID) }
        .disabled(!actions.canEdit)
        .accessibilityLabel("Edit message")
        .accessibilityHint("Moves the text and files back to the message field.")
        .accessibilityIdentifier("delivery-edit")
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

/// Above the controls in Terminal and Changes, where the message's bubble does not show: where to find a message that
/// needs a decision.
struct UnsentMessageBar: View {
  let model: SessionDetailModel

  var body: some View {
    if model.mode != .chat, let message = model.undecidedMessage {
      HStack(spacing: 8) {
        Image(systemName: message.canRetry ? "exclamationmark.circle.fill" : "questionmark.circle.fill")
          .foregroundStyle(message.canRetry ? Palette.failed : Palette.needsYou)
          .accessibilityHidden(true)
        Text(message.canRetry ? "A message was not sent" : "Tamok can’t confirm a message arrived")
          .foregroundStyle(Palette.ink)
          .frame(maxWidth: .infinity, alignment: .leading)
        Button("Show", action: model.openApprovalInChat)
          .fontWeight(.semibold)
          .foregroundStyle(Palette.ink)
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(.rect)
          .accessibilityHint("Opens the message in Chat.")
          .accessibilityIdentifier("delivery-show-unsent")
      }
      .font(.hanken(.footnote))
      .buttonStyle(.plain)
      .padding(.horizontal, 14)
      .cardBackground(radius: 12)
      .accessibilityElement(children: .contain)
    }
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
