import SwiftUI

struct InboxSurfaceView: View {
  let snapshot: InboxSnapshot
  let compact: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: compact ? 4 : 8) {
      if snapshot.refreshed == nil {
        Label("Open Tamok to load your inbox", systemImage: "tray")
      } else {
        if let first = snapshot.firstWaiting {
          Text(first.title).font(.headline).lineLimit(1).privacySensitive()
          Text(first.machine).font(.caption).foregroundStyle(.secondary).lineLimit(1).privacySensitive()
        } else {
          Label("Inbox", systemImage: "tray").font(.headline)
        }
        let counts = snapshot.counts
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4, alignment: .leading), count: compact ? 2 : 3)
        LazyVGrid(columns: columns, alignment: .leading, spacing: 3) {
          ForEach(InboxSurfaceSession.State.allCases, id: \.self) { state in
            Text("\(counts[state, default: 0]) \(state.label.lowercased())")
              .font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
          }
        }
        if let refreshed = snapshot.refreshed {
          Text("Updated \(refreshed, style: .time)").font(.caption2).foregroundStyle(.secondary)
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct InboxAnswerView: View {
  let answer: String
  var body: some View {
    Label(answer, systemImage: "tray").padding().privacySensitive()
  }
}
