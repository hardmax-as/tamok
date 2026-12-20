import SwiftUI
import TamokClient
import TamokProtocol

/// A finished session to archive, by its machine and that machine's own session.
struct ArchiveTarget: Identifiable, Equatable {
  let hostId: String
  let hostName: String?
  let session: SessionSummary

  var id: String {
    "\(hostId)/\(session.id)"
  }
}

/// Archive a finished session. The sheet names the session, its machine, folder and branch, and says what Archive does
/// before the tap: it hides the session and can be undone. The phone never ends a terminal. No check made before
/// ending it can rule out a job its shell starts in between, so the sheet says to close the terminal on the Mac.
struct ArchiveSessionSheet: View {
  let target: ArchiveTarget
  /// Returns the host's refusal in words, or nil once the write succeeded.
  let archive: () async -> String?
  @State private var working = false
  @State private var refusal: String?
  @Environment(\.dismiss) private var dismiss

  /// Whether the row menu offers "Archive…" for `session`: never while the agent works or needs the user.
  static func offers(_ session: SessionSummary) -> Bool {
    switch session.state {
    case .working, .needsYou:
      false
    case .idle, .done, .failed, .unknown:
      session.capabilities.contains(.park) && session.parking == nil
    }
  }

  private var session: SessionSummary {
    target.session
  }

  private var machine: String {
    target.hostName ?? "the Mac"
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          detail("Session", VTSanitizer.plainText(session.title), id: "archive-session-title")
          detail("Machine", machine, id: "archive-session-machine")
          if let cwd = session.cwd {
            detail("Folder", VTSanitizer.plainText(cwd), id: "archive-session-folder")
          }
          if let branch = session.branch {
            detail("Branch", VTSanitizer.plainText(branch), id: "archive-session-branch")
          }
        }
        Section {
          Button {
            run()
          } label: {
            HStack {
              Text("Archive")
              if working {
                Spacer()
                ProgressView()
              }
            }
          }
          .accessibilityIdentifier("archive-confirm")
        } footer: {
          Text(
            """
            Hides it from the inbox on all your devices, under Parked. Unpark brings it back, and it returns by \
            itself if the agent needs you. The terminal stays open on \(machine); close it there when you are done.
            """
          )
          .accessibilityIdentifier("archive-footer")
        }
        if let refusal {
          Section {
            Text(verbatim: refusal)
              .foregroundStyle(Palette.failed)
              .accessibilityIdentifier("archive-refusal")
          }
        }
      }
      .navigationTitle("Archive Session")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("archive-cancel")
        }
      }
      .disabled(working)
    }
    .font(.hanken(.body))
    .tint(Palette.ink)
    .presentationDetents([.large])
    .accessibilityIdentifier("archive-sheet")
  }

  private func run() {
    working = true
    refusal = nil
    Task {
      let failure = await archive()
      working = false
      if let failure {
        refusal = failure
      } else {
        dismiss()
      }
    }
  }

  private func detail(_ label: String, _ value: String, id: String) -> some View {
    LabeledContent(label) {
      Text(verbatim: value)
        .lineLimit(2)
        .truncationMode(.middle)
        .accessibilityIdentifier(id)
    }
  }
}
