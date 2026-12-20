import SwiftUI
import TamokClient

struct WorkspaceUsageBar: View {
  let usage: WorkspaceUsage
  let refresh: () async -> Void
  @State private var showsDetails = false
  @State private var refreshing = false
  @Environment(\.locale) private var locale
  @Environment(\.colorScheme) private var scheme
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    if !usage.providers.isEmpty {
      barRow
        .fixedSize(horizontal: false, vertical: true)
        .font(typeSize.isAccessibilitySize ? .title3 : .caption)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        // No surface of its own (TAM-175): the main area's and the sidebar's surfaces run under the bar, as they run
        // under the top bar, and both turn solid with Reduce Transparency or Increase Contrast.
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Usage limits")
        .accessibilityValue(accessibilitySummary)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens usage details.")
        .accessibilityAction { showsDetails = true }
        .accessibilityAction(named: "Refresh usage", requestRefresh)
        .accessibilityIdentifier("workspace.usage")
        .popover(isPresented: $showsDetails, arrowEdge: .bottom) { details }
    }
  }

  private var barRow: some View {
    HStack(spacing: 8) {
      Button { showsDetails = true } label: {
        HStack(spacing: 8) {
          Text("Used").foregroundStyle(.secondary)
          Divider().padding(.vertical, 2)
          ViewThatFits(in: .horizontal) {
            readings.fixedSize()
            ScrollView(.horizontal) { readings }.scrollIndicators(.hidden)
          }
        }
        .contentShape(Rectangle())
      }
      refreshButton
      Spacer(minLength: 0)
    }
  }

  private var refreshButton: some View {
    Button("Refresh usage", systemImage: "arrow.clockwise", action: requestRefresh)
      .labelStyle(.iconOnly)
      .foregroundStyle(.secondary)
      .help("Refresh usage from connected hosts")
      .disabled(refreshing)
  }

  private var accessibilitySummary: String {
    usage.providers
      .map { "\($0.provider.name), \($0.value(locale: locale)), \($0.reset)" }
      .joined(separator: ". ")
  }

  private func requestRefresh() {
    guard !refreshing else { return }
    refreshing = true
    Task {
      await refresh()
      refreshing = false
    }
  }

  private var readings: some View {
    HStack(spacing: 9) {
      ForEach(usage.providers) { reading in
        HStack(spacing: 4) {
          if let image = SidebarAgentMark.image(reading.provider.mark, scheme: scheme) {
            let side: CGFloat = typeSize.isAccessibilitySize ? 18 : 14
            Image(decorative: image, scale: 1)
              .resizable().scaledToFit().saturation(0).frame(width: side, height: side)
          } else {
            Image(systemName: "terminal")
          }
          Text(verbatim: reading.provider.name)
          Text(verbatim: reading.value(locale: locale)).monospacedDigit().foregroundStyle(color(reading.level))
        }
        .help("\(reading.title) · \(reading.reset)")
      }
    }
    .lineLimit(1)
  }

  private func color(_ level: WorkspaceUsage.Level) -> Color {
    switch level {
    case .normal: .primary
    case .warning: .orange
    case .critical: .red
    }
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Usage limits").font(.headline)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(usage.windows) { reading in
            VStack(alignment: .leading, spacing: 3) {
              HStack {
                Text(verbatim: reading.title)
                Spacer()
                Text(verbatim: reading.value(locale: locale)).monospacedDigit().foregroundStyle(color(reading.level))
              }
              Text(verbatim: reading.reset).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
          }
        }
      }
      .frame(maxHeight: 320)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding()
    .frame(width: 360)
  }
}
