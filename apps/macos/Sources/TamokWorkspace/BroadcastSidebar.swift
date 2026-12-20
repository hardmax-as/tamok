import SwiftUI
import TamokClient

/// Sidebar entry point for multi-session broadcast (`TAM-261`). Checks verified offers upfront so the user
/// never clicks into a dead-end empty recipient picker.
struct BroadcastSidebarAction: View {
  let workspace: Workspace
  let open: () -> Void

  static let unavailableHint = "Start or open a verified agent session to broadcast."

  var body: some View {
    let offers = WorkspaceBroadcast.offers(in: workspace)
    VStack(alignment: .leading, spacing: 4) {
      Button(action: open) {
        Label("Message Agents…", systemImage: "bubble.left.and.bubble.right")
          .lineLimit(1)
      }
      .disabled(offers.isEmpty)
      .help(
        offers.isEmpty
          ? Self.unavailableHint
          : "Send one reviewed message to \(offers.count) verified \(offers.count == 1 ? "session" : "sessions")."
      )
      .accessibilityIdentifier("workspace.selectBroadcast")
      if offers.isEmpty {
        Text(Self.unavailableHint)
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("workspace.broadcastUnavailable")
      }
    }
  }
}

struct BroadcastSidebar: View {
  let workspace: Workspace
  let draft: WorkspaceBroadcast
  let close: () -> Void
  @State private var showsComposer = false

  var body: some View {
    BroadcastSelection(workspace: workspace, draft: draft, close: close) { showsComposer = true }
      .sheet(isPresented: $showsComposer, onDismiss: close) {
        BroadcastComposer(workspace: workspace, draft: draft)
      }
  }
}

struct BroadcastSelection: View {
  let workspace: Workspace
  let draft: WorkspaceBroadcast
  let close: () -> Void
  let showComposer: () -> Void

  var body: some View {
    let offers = WorkspaceBroadcast.offers(in: workspace)
    let count = draft.selected(from: offers).count
    VStack(alignment: .leading, spacing: 8) {
      Text("Select recipients").font(.headline).padding(.horizontal)
      if offers.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Label("No verified agent prompts", systemImage: "bubble.left.and.bubble.right")
            .font(.subheadline.weight(.medium))
          Text(BroadcastSidebarAction.unavailableHint)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        Spacer()
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(offers) { row in
              Toggle(isOn: Binding(
                get: { draft.selection[row.id] == row },
                set: { draft.select(row, selected: $0) }
              )) {
                BroadcastRecipientLabel(row: row)
              }
              .toggleStyle(.checkbox)
              .accessibilityIdentifier("broadcast.select.\(row.id.text)")
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal)
        }
        .accessibilityLabel("Broadcast recipients")
      }
      HStack {
        Button("Cancel", action: close)
        Spacer()
        Button(count == 1 ? "Send to 1 session…" : "Send to \(count) sessions…") {
          draft.compose(in: workspace)
          if draft.phase == .composing {
            showComposer()
          }
        }
        .disabled(count == 0)
        .accessibilityIdentifier("broadcast.compose")
      }
      .padding(.horizontal)
    }
    .padding(.vertical, 8)
    .tint(.gray)
  }
}

private struct BroadcastRecipientLabel: View {
  let row: WorkspaceBroadcastRecipient

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: row.title)
        .lineLimit(1)
        .truncationMode(.tail)
      Text(verbatim: row.compactAddress)
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .help(row.address)
    .accessibilityElement(children: .combine)
  }
}

struct BroadcastComposer: View {
  @Environment(\.dismiss) private var dismiss
  let workspace: Workspace
  @Bindable var draft: WorkspaceBroadcast
  var active: () -> Bool = { NSApp.isActive }
  @FocusState private var editing: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(draft.phase == .finished ? "Broadcast results" : "Broadcast message").font(.title2)
      if draft.phase == .composing {
        TextField("Message", text: $draft.text, axis: .vertical)
          .lineLimit(3 ... 8)
          .focused($editing)
          .accessibilityIdentifier("broadcast.message")
      } else {
        ScrollView { Text(verbatim: draft.text).frame(maxWidth: .infinity, alignment: .leading) }
          .frame(maxHeight: 90)
      }
      Text("Recipients (\(draft.recipients.count))").font(.headline)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(draft.recipients) { row in
            HStack {
              BroadcastRecipientLabel(row: row)
              Spacer()
              if let result = draft.delivery[row.id] {
                Text(verbatim: label(result))
              }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(Text(verbatim: [row.title, row.address, draft.delivery[row.id].map(label)]
                .compactMap(\.self).joined(separator: ", ")))
            .accessibilityIdentifier("broadcast.recipient.\(row.id.text)")
          }
        }
      }
      HStack {
        Spacer()
        if draft.phase == .composing {
          Button("Cancel") {
            draft.dismiss()
            dismiss()
          }.keyboardShortcut(.cancelAction)
          Button(draft.recipients.count == 1 ? "Send to 1 session" : "Send to \(draft.recipients.count) sessions") {
            Task { await draft.confirm(in: workspace, active: active) }
          }
          .keyboardShortcut(.return, modifiers: .command)
          .disabled(!draft.canSend)
          .accessibilityIdentifier("broadcast.confirm")
        } else if draft.phase == .finished {
          Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        } else {
          ProgressView().controlSize(.small).accessibilityLabel("Sending broadcast")
        }
      }
    }
    .padding(20)
    .frame(minWidth: 440, minHeight: 320)
    .tint(.gray)
    .interactiveDismissDisabled(draft.phase == .sending)
    .onAppear { editing = true }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
      draft.stopPending()
    }
    .onDisappear { draft.dismiss() }
  }

  private func label(_ result: WorkspaceBroadcast.Delivery) -> String {
    switch result {
    case .queued: "Queued"
    case .sending: "Sending…"
    case .sent: "Sent"
    case let .failed(reason): "Failed · \(reason)"
    }
  }
}
