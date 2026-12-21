import SwiftUI
import TamokClient
import TamokProtocol

/// A session to snooze until a chosen time, by its machine and that machine's own session id (TAM-138).
struct SnoozeTarget: Identifiable, Equatable {
  let hostId: String
  let sessionId: String
  let title: String

  var id: String {
    "\(hostId)/\(sessionId)"
  }
}

/// Park, snooze or unpark one inbox row (TAM-138). Only from a tap; the host keeps the state for every paired device,
/// and nothing reaches the agent. Hidden for a host without `.park` and while the agent needs the user.
struct ParkActions: View {
  let session: SessionSummary
  let now: Date
  /// Parking changes the Mac, so it waits for a required update (`WriteGate`).
  var needsUpdate = false
  let park: (Date?) -> Void
  let unpark: () -> Void
  let chooseTime: () -> Void

  var body: some View {
    if session.capabilities.contains(.park) {
      if needsUpdate {
        Button {} label: {
          Label("Update Tamok to park", systemImage: "moon.zzz")
        }
        .disabled(true)
        .accessibilityIdentifier("park-blocked-update")
      } else if Self.needsYou(session.state) {
        Button {} label: {
          Label("Respond before parking", systemImage: "moon.zzz")
        }
        .disabled(true)
        .accessibilityIdentifier("park-blocked-needs-you")
      } else if session.parking == nil {
        Button { park(nil) } label: {
          Label("Park", systemImage: "moon.zzz")
        }
        .accessibilityIdentifier("park-action")
        Menu {
          ForEach(SnoozePreset.allCases) { preset in
            Button(preset.label) { park(preset.until(from: now)) }
              .accessibilityIdentifier("snooze-\(preset.rawValue)")
          }
          Button("Choose Time…", action: chooseTime)
            .accessibilityIdentifier("snooze-choose")
        } label: {
          Label("Snooze", systemImage: "clock")
        }
        .accessibilityIdentifier("snooze-menu")
      } else {
        Button(action: unpark) {
          Label("Unpark", systemImage: "sun.max")
        }
        .accessibilityIdentifier("unpark-action")
      }
    }
  }

  static func needsYou(_ state: SessionState) -> Bool {
    if case .needsYou = state {
      true
    } else {
      false
    }
  }
}

/// "Choose Time…": a date and time within the next 30 days, as the host accepts.
struct SnoozeTimeSheet: View {
  let target: SnoozeTarget
  let snooze: (Date) -> Void
  @State private var until: Date
  @Environment(\.dismiss) private var dismiss
  private let earliest: Date
  private let latest: Date

  init(target: SnoozeTarget, now: Date = Date(), snooze: @escaping (Date) -> Void) {
    self.target = target
    self.snooze = snooze
    earliest = now.addingTimeInterval(60)
    latest = now.addingTimeInterval(30 * 24 * 3600 - 60)
    _until = State(initialValue: SnoozePreset.tomorrowMorning.until(from: now))
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          DatePicker("Until", selection: $until, in: earliest ... latest)
            .datePickerStyle(.graphical)
            .accessibilityIdentifier("snooze-date")
        } footer: {
          Text("It comes back sooner if the agent needs you.")
        }
      }
      .navigationTitle(Text(verbatim: VTSanitizer.plainText(target.title)))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Snooze") {
            snooze(until)
            dismiss()
          }
          .fontWeight(.semibold)
          .accessibilityIdentifier("snooze-confirm")
        }
      }
    }
    .font(.hanken(.body))
    .tint(Palette.ink)
    .presentationDetents([.large])
  }
}
