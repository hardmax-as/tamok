import SwiftUI
import TamokClient
import TamokProtocol

struct BroadcastView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dismiss) private var dismiss
  @State private var draft = BroadcastModel()

  private var rows: [BroadcastRecipient] {
    let live = app.hosts.filter(\.store.connection.isLive)
    let epochs = Dictionary(uniqueKeysWithValues: live.compactMap { host in host.store.liveID.map { (host.id, $0) } })
    return BroadcastRecipient.candidates(in: InboxMerge.merge(live.map(\.inboxSource)), live: epochs)
  }

  var body: some View {
    NavigationStack {
      switch draft.phase {
      case .selecting:
        selection.navigationTitle("Broadcast").toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
      case let .review(review):
        List {
          Section("Message") { Text(verbatim: review.message) }
          Section("Recipients (\(review.recipients.count))") {
            ForEach(review.recipients) { label($0) }
          }
          Button("Send to \(review.recipients.count)") { Task { await draft.confirm(send: dispatch) } }
            .accessibilityIdentifier("broadcast-confirm")
        }
        .navigationTitle("Review broadcast")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Back") { draft.edit() } } }
      case let .sending(review):
        results(review).navigationTitle("Sending").interactiveDismissDisabled()
      case let .results(review):
        results(review).navigationTitle("Broadcast results").toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
      }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active {
        draft.leaveForeground()
      }
    }
  }

  private var selection: some View {
    @Bindable var draft = draft
    let candidates = rows
    let visible = draft.visible(candidates)
    let count = draft.selected(candidates).count
    return Form {
      Section("Message") {
        TextField("Message", text: $draft.message, axis: .vertical)
          .accessibilityIdentifier("broadcast-message")
        if let warning = BroadcastMessage.contentWarning(draft.message) {
          Text(warning)
        }
        Menu {
          ForEach(BroadcastModel.saved, id: \.self) { value in Button(value) { draft.message = value } }
        } label: {
          Text("Saved messages")
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("broadcast-saved-messages")
      }
      Section("Filters") {
        Picker("State", selection: $draft.filter) {
          ForEach(BroadcastModel.Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        Picker("Host", selection: $draft.host) {
          Text("All hosts").tag(nil as String?)
          ForEach(app.hosts) { Text($0.name).tag(Optional($0.id)) }
        }
        Picker("Repo or folder", selection: $draft.folder) {
          Text("All folders").tag(nil as String?)
          ForEach(Set(candidates.flatMap { [$0.folder, $0.repo].compactMap(\.self) }).sorted(), id: \.self) {
            Text(verbatim: $0).tag(Optional($0))
          }
        }
      }
      Section("Recipients") {
        if candidates.isEmpty {
          Text("No sessions are ready for broadcast. A connected host must verify the agent and its input prompt.")
        } else if visible.isEmpty {
          Text("No eligible sessions match these filters.")
        } else {
          Button("Select all matching") { draft.selectVisible(candidates) }
          ForEach(visible) { row in
            let selected = draft.selection[row.id] == row.revision
            Button { draft.toggle(row) } label: {
              HStack {
                label(row)
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
              }
            }
            .accessibilityValue(selected ? "Selected" : "Unselected")
          }
        }
      }
      Button(count == 1 ? "Review 1 recipient" : "Review \(count) recipients") { draft.review(candidates) }
        .disabled(count == 0 || !BroadcastMessage.isValid(draft.message))
        .accessibilityIdentifier("broadcast-review")
    }
  }

  private func label(_ row: BroadcastRecipient) -> some View {
    VStack(alignment: .leading) {
      Text(verbatim: row.title)
      Text(verbatim: "\(row.host) · \(row.key.sessionId)").font(.caption)
      Text(StatusStyle.label(for: row.state)).font(.caption).foregroundStyle(.secondary)
    }
  }

  private func results(_ review: BroadcastModel.Review) -> some View {
    List(review.recipients) { row in
      VStack(alignment: .leading, spacing: 4) {
        label(row)
        switch draft.outcomes[row.id] {
        case .sent: Text("Sent").accessibilityIdentifier("broadcast-sent")
        case let .skipped(reason): Text("Skipped · \(reason)").accessibilityIdentifier("broadcast-skipped")
        case let .failed(reason): Text("Failed · \(reason)")
        case nil: ProgressView()
        }
      }
    }
  }

  private func dispatch(_ row: BroadcastRecipient, message: String) async -> BroadcastModel.Outcome {
    guard scenePhase == .active else { return .skipped("The app left the foreground.") }
    guard let host = app.host(id: row.key.hostId), host.store.connection.isLive,
          host.store.sessions[row.key.sessionId]?.broadcastRevision == row.revision
    else { return .skipped("Session changed or disconnected.") }
    do {
      try await host.client.broadcast(message, sessionId: row.key.sessionId, revision: row.revision, liveID: row.liveID)
      return .sent
    } catch {
      if error == .notConnected {
        return .skipped("Host disconnected.")
      }
      if case let .server(reason) = error, reason.noSessionInput == true {
        return .skipped(reason.message)
      }
      return .failed(error.message)
    }
  }
}
