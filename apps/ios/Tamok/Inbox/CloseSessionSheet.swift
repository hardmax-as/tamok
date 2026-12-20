import SwiftUI
import TamokClient
import TamokProtocol

/// A managed terminal session to close remotely after explicit confirmation.
struct CloseTarget: Identifiable, Equatable {
  let hostId: String
  let hostName: String?
  let session: SessionSummary

  var id: String {
    "\(hostId)/\(session.id)"
  }
}

/// Confirmation sheet before closing a managed terminal session (Tamok Rosta) from the phone.
/// Highlights active work or pending prompts clearly before the destructive tap.
struct CloseSessionSheet: View {
  let target: CloseTarget
  /// Performs the close (`force` = true when the session is active or after user confirms interrupting it).
  /// Returns the host's refusal in words, or nil once closed.
  let close: (Bool) async -> String?
  /// Called right after the host confirms the terminal closed, with the plain-text session title.
  var onClosed: ((String) -> Void)?
  @State private var working = false
  @State private var refusal: String?
  @State private var requiresForce = false
  @Environment(\.dismiss) private var dismiss

  static func offers(_ session: SessionSummary) -> Bool {
    session.capabilities.contains(.closeSession)
  }

  static func isActive(_ state: SessionState) -> Bool {
    switch state {
    case .working, .needsYou: true
    case .idle, .done, .failed, .unknown: false
    }
  }

  private var session: SessionSummary {
    target.session
  }

  private var machine: String {
    target.hostName ?? "the Mac"
  }

  private var activeWarning: Bool {
    Self.isActive(session.state) || requiresForce
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          detail("Session", VTSanitizer.plainText(session.title), id: "close-session-title")
          detail("Machine", machine, id: "close-session-machine")
          detail("Status", StatusStyle.label(for: session.state), id: "close-session-status")
          if let cwd = session.cwd {
            detail("Folder", VTSanitizer.plainText(cwd), id: "close-session-folder")
          }
          if let branch = session.branch {
            detail("Branch", VTSanitizer.plainText(branch), id: "close-session-branch")
          }
        } header: {
          Text("Confirm closing this terminal")
        }
        if activeWarning {
          Section {
            Label {
              Text(
                "This agent is currently active. Closing the terminal will interrupt and terminate the running "
                  + "process on \(machine). Uncommitted files on disk stay untouched."
              )
              .font(.hanken(.callout))
            } icon: {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.failed)
            }
            .accessibilityIdentifier("close-session-active-warning")
          }
        }
        Section {
          Button(role: .destructive) {
            run(force: activeWarning)
          } label: {
            HStack {
              Text(activeWarning ? "Interrupt & Close Terminal" : "Close Terminal")
              if working {
                Spacer()
                ProgressView()
              }
            }
          }
          .accessibilityIdentifier("close-session-confirm")
        } footer: {
          Text(
            "Ends this terminal session on \(machine). Saved agent conversations can still be resumed later, "
              + "and files in the repository are not deleted."
          )
          .accessibilityIdentifier("close-session-footer")
        }
        if let refusal {
          Section {
            Text(verbatim: refusal)
              .foregroundStyle(Palette.failed)
              .accessibilityIdentifier("close-session-refusal")
          }
        }
      }
      .navigationTitle("Close Terminal")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("close-session-cancel")
        }
      }
      .disabled(working)
    }
    .font(.hanken(.body))
    .tint(Palette.ink)
    .presentationDetents([.large])
    .accessibilityIdentifier("close-session-sheet")
  }

  private func run(force: Bool) {
    guard !working else { return }
    working = true
    refusal = nil
    Task {
      let failure = await close(force)
      working = false
      if let failure {
        refusal = failure
        if !force, failure.localizedCaseInsensitiveContains("force close") {
          requiresForce = true
        }
      } else {
        let title = VTSanitizer.plainText(session.title)
        dismiss()
        onClosed?(title)
      }
    }
  }

  private func detail(_ label: String, _ value: String, id: String) -> some View {
    LabeledContent(label) {
      Text(verbatim: value)
        .lineLimit(2)
        .truncationMode(.middle)
        .multilineTextAlignment(.trailing)
        .accessibilityIdentifier(id)
    }
  }
}

extension SessionHeader {
  init(
    session: SessionSummary,
    mode: Binding<SessionDetailModel.Mode>,
    subagentCount: Int,
    pinKey: String,
    hostName: String?,
    voice: VoiceModel? = nil,
    onSubagents: @escaping () -> Void,
    onRenameTarget: @escaping (RenameTarget) -> Void,
    onCloseTarget: @escaping (CloseTarget) -> Void
  ) {
    let hostId = HostSessionKey(pinKey)?.hostId ?? ""
    self.init(
      session: session,
      mode: mode,
      subagentCount: subagentCount,
      showSubagents: onSubagents,
      voice: voice,
      onRename: RenameSessionSheet.offers(session)
        ? { onRenameTarget(RenameTarget(hostId: hostId, hostName: hostName, session: session)) }
        : nil,
      onClose: CloseSessionSheet.offers(session)
        ? { onCloseTarget(CloseTarget(hostId: hostId, hostName: hostName, session: session)) }
        : nil
    )
  }
}

/// Floating confirmation pill shown briefly on the inbox after a session is closed.
struct InboxToastMessage: Identifiable, Equatable {
  let id = UUID()
  let text: String
}

private struct InboxToastOverlayModifier: ViewModifier {
  @Binding var toast: InboxToastMessage?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .bottom) {
        if let toast {
          Button {
            dismiss()
          } label: {
            HStack(spacing: 8) {
              Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Palette.working)
              Text(verbatim: toast.text)
                .font(.hanken(.footnote, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .lineLimit(2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .controlGlass(Capsule(), rim: Palette.controlBorder, interactive: false)
            .shadow(color: .black.opacity(0.16), radius: 12, y: 6)
          }
          .buttonStyle(.plain)
          .padding(.horizontal, 20)
          .padding(.bottom, 16)
          .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
          .accessibilityIdentifier("inbox-toast")
        }
      }
      .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: toast?.id)
      .task(id: toast?.id) {
        guard toast != nil else { return }
        try? await Task.sleep(for: .seconds(2.6))
        guard !Task.isCancelled else { return }
        dismiss()
      }
  }

  private func dismiss() {
    if reduceMotion {
      toast = nil
    } else {
      withAnimation(.snappy(duration: 0.22)) {
        toast = nil
      }
    }
  }
}

struct SessionUnavailableView: View {
  let closedLocally: Bool

  var body: some View {
    Group {
      if closedLocally {
        EmptyStateView(
          title: "Terminal closed", symbol: "checkmark.circle", message: "Returning to your inbox…"
        )
      } else {
        EmptyStateView(
          title: "Session ended", symbol: "xmark.circle", message: "The host no longer reports this session."
        )
        .accessibilityIdentifier("session-gone")
      }
    }
    .frame(maxHeight: .infinity)
  }
}

extension View {
  func inboxClosePresentation(
    target: Binding<CloseTarget?>,
    toast: Binding<InboxToastMessage?>,
    clientFor: @escaping (String) -> (any HostClient)?
  ) -> some View {
    sheet(item: target) { item in
      CloseSessionSheet(
        target: item,
        close: { force in
          await performCloseSession(target: item, force: force, client: clientFor(item.hostId))
        },
        onClosed: { title in
          toast.wrappedValue = InboxToastMessage(text: "Closed “\(title)”")
        }
      )
    }
    .modifier(InboxToastOverlayModifier(toast: toast))
  }

  func sessionManageSheets(
    renaming: Binding<RenameTarget?>,
    closing: Binding<CloseTarget?>,
    client: (any HostClient)?,
    onClosed: ((String) -> Void)? = nil
  ) -> some View {
    sessionRenameSheet(target: renaming, client: client)
      .sheet(item: closing) { item in
        CloseSessionSheet(
          target: item,
          close: { force in
            await performCloseSession(target: item, force: force, client: client)
          },
          onClosed: onClosed
        )
      }
  }
}

private func performCloseSession(
  target: CloseTarget,
  force: Bool,
  client: (any HostClient)?
) async -> String? {
  guard let client else { return ConnectionError.notConnected.message }
  do {
    try await client.close(sessionId: target.session.id, force: force)
    return nil
  } catch {
    if case let .server(wire) = error, wire.code == .unknownSession {
      return "This terminal is already closed."
    }
    return error.message
  }
}
