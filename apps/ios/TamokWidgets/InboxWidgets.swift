import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct InboxWidgets: WidgetBundle {
  var body: some Widget {
    InboxWidget()
    MachineActivityWidget()
    InboxControl()
  }
}

private struct InboxEntry: TimelineEntry {
  let date: Date
  let snapshot: InboxSnapshot
}

private struct InboxTimeline: TimelineProvider {
  func placeholder(in _: Context) -> InboxEntry {
    InboxEntry(date: .now, snapshot: InboxSnapshot())
  }

  func getSnapshot(in _: Context, completion: @escaping (InboxEntry) -> Void) {
    completion(InboxEntry(date: .now, snapshot: .read()))
  }

  func getTimeline(in _: Context, completion: @escaping (Timeline<InboxEntry>) -> Void) {
    completion(Timeline(entries: [InboxEntry(date: .now, snapshot: .read())], policy: .never))
  }
}

private struct InboxWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: InboxSnapshot.widgetKind, provider: InboxTimeline()) { entry in
      InboxWidgetEntry(snapshot: entry.snapshot)
    }
    .configurationDisplayName("Inbox")
    .description("Session counts and the session that needs you first.")
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

private struct InboxWidgetEntry: View {
  @Environment(\.widgetFamily) var family
  let snapshot: InboxSnapshot

  var body: some View {
    InboxSurfaceView(snapshot: snapshot, compact: family == .systemSmall)
      .containerBackground(.background, for: .widget)
      .widgetURL(InboxDestination.url(session: snapshot.firstWaiting?.id))
  }
}

private struct MachineActivityWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: InboxActivityAttributes.self) { context in
      VStack(alignment: .leading) {
        Text(context.attributes.displayName ?? "Mac").font(.caption).privacySensitive()
        Text("\(context.state.working) working · \(context.state.needsYou) needs you").font(.headline)
        if context.isStale {
          Text("Last known counts").font(.caption)
        }
      }.padding().widgetURL(InboxDestination.url())
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.center) {
          Text(context.attributes.displayName ?? "Mac").privacySensitive()
        }
        DynamicIslandExpandedRegion(.bottom) {
          Text("\(context.state.working) working · \(context.state.needsYou) needs you")
        }
      } compactLeading: {
        Label("\(context.state.working)", systemImage: "terminal").labelStyle(.titleAndIcon)
          .accessibilityLabel("\(context.state.working) working")
      } compactTrailing: {
        Text("! \(context.state.needsYou)").accessibilityLabel("\(context.state.needsYou) needs you")
      } minimal: {
        Text("\(context.state.needsYou)").accessibilityLabel("\(context.state.needsYou) needs you")
      }.widgetURL(InboxDestination.url())
    }
  }
}

private struct InboxControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "com.hardmax.tamok.open-inbox") {
      ControlWidgetButton(action: OpenInboxIntent()) { Label("Inbox", systemImage: "tray") }
    }
    .displayName("Open inbox")
    .description("Open the session inbox in Tamok.")
  }
}
