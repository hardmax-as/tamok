import SwiftUI

public struct FeatureAnnouncementSheet: View {
  public let pages: [FeatureAnnouncement]
  @Environment(\.accessibilityReduceMotion) private var prefersReducedMotion
  private let reduceMotion: Bool
  private let didDisplay: (String) -> Void
  private let onAction: (String) -> Void
  @State private var index = 0
  @Environment(\.colorScheme) private var scheme
  @ScaledMetric(relativeTo: .body) private var mediaHeight = 212.0
  private var ink: Color {
    scheme == .dark ? .white : .black
  }

  private var secondaryInk: Color {
    Color(white: scheme == .dark ? 0.78 : 0.28)
  }

  @Environment(\.dismiss) private var dismiss
  @AccessibilityFocusState private var focusedTitle: Bool

  public init(
    pages: [FeatureAnnouncement], reduceMotion: Bool = false, didDisplay: @escaping (String) -> Void = { _ in },
    onAction: @escaping (String) -> Void = { _ in }
  ) {
    self.reduceMotion = reduceMotion
    self.pages = pages
    self.didDisplay = didDisplay
    self.onAction = onAction
  }

  public var body: some View {
    if pages.indices.contains(index) {
      let page = pages[index]
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Text("What’s new").font(.headline).foregroundStyle(secondaryInk)
          Spacer()
          Button { dismiss() } label: {
            Image(systemName: "xmark").frame(width: 28, height: 28)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Close")
          .keyboardShortcut(.cancelAction)
        }
        #if os(macOS)
          HStack(alignment: .center, spacing: 24) {
            copy(page)
            media(page).frame(width: 270)
          }
        #else
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              copy(page)
              media(page)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        #endif
        HStack(spacing: 12) {
          if pages.count > 1 {
            Button { index -= 1 } label: { Image(systemName: "chevron.left") }
              .buttonStyle(.plain).disabled(index == 0).accessibilityLabel("Previous feature")
            Text("\(index + 1) of \(pages.count)").font(.caption).monospacedDigit()
            Button { index += 1 } label: { Image(systemName: "chevron.right") }
              .buttonStyle(.plain).disabled(index == pages.count - 1).accessibilityLabel("Next feature")
          }
          Spacer()
          Button {
            if let action = page.action {
              onAction(action)
            }
            if index + 1 < pages.count {
              index += 1
            } else {
              dismiss()
            }
          } label: {
            Text(page.primaryTitle ?? (index + 1 < pages.count ? "Continue" : "Done"))
              .fontWeight(.semibold).padding(.horizontal, 14).padding(.vertical, 7)
              .foregroundStyle(scheme == .dark ? Color.black : .white).background(ink, in: .capsule)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(24)
      .foregroundStyle(ink)
      .background(Color(white: scheme == .dark ? 0.12 : 0.97).opacity(0.78))
      .background(.regularMaterial)
      .tint(ink)
      #if os(macOS)
        .frame(width: 650)
      #endif
        .onChange(of: page.id, initial: true) { _, id in
          didDisplay(id)
          focusedTitle = true
        }
    }
  }

  @ViewBuilder private func media(_ page: FeatureAnnouncement) -> some View {
    let pane = AnnouncementMedia(page: page, reduceMotion: prefersReducedMotion || reduceMotion).id(page.id)
    if case .live = page.media {
      pane.fixedSize(horizontal: false, vertical: true)
    } else {
      pane.frame(height: mediaHeight)
    }
  }

  private func copy(_ page: FeatureAnnouncement) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(verbatim: page.title).font(.largeTitle.bold())
        .accessibilityAddTraits(.isHeader).accessibilityFocused($focusedTitle)
      ForEach(page.paragraphs, id: \.self) { text in
        Text(verbatim: text).foregroundStyle(secondaryInk)
      }
      let handles = page.validatedContributors
      if !handles.isEmpty {
        contributorsRow(handles)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func contributorsRow(_ handles: [String]) -> some View {
    HStack(spacing: 6) {
      Image(systemName: "person.2")
        .font(.caption)
        .foregroundStyle(secondaryInk)
        .accessibilityHidden(true)
      ForEach(handles, id: \.self) { handle in
        if let url = FeatureAnnouncement.gitHubProfileURL(for: handle) {
          Link("@\(handle)", destination: url)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(ink.opacity(0.08), in: Capsule())
        }
      }
    }
    .padding(.top, 2)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("announcement-contributors")
  }
}

public extension View {
  func featureAnnouncements(_ history: AnnouncementHistory, ready: Bool) -> some View {
    modifier(AnnouncementPresenter(history: history, ready: ready))
  }
}

private struct AnnouncementPresenter: ViewModifier {
  let history: AnnouncementHistory
  let ready: Bool
  @State private var checked = false
  private struct Release: Identifiable {
    let id = UUID()
    let pages: [FeatureAnnouncement]
  }

  @State private var release: Release?

  func body(content: Content) -> some View {
    content
      .onChange(of: ready, initial: true) { _, ready in
        if !ready {
          release = nil
        }
        guard ready, !checked else { return }
        checked = true
        let pending = history.pending()
        if !pending.isEmpty {
          release = Release(pages: pending)
        }
      }
      .sheet(item: $release) { release in
        FeatureAnnouncementSheet(pages: release.pages, didDisplay: history.didDisplay)
      }
  }
}

public struct FeatureAnnouncementSettings: View {
  let history: AnnouncementHistory
  @AppStorage private var suppressed: Bool
  @State private var showAll = false

  public init(history: AnnouncementHistory) {
    self.history = history
    _suppressed = AppStorage(wrappedValue: false, AnnouncementHistory.optOutKey, store: history.defaults)
  }

  public var body: some View {
    Toggle("Don’t show feature announcements", isOn: $suppressed)
      .disabled(history.defaults == nil)
      .accessibilityIdentifier("announcement-opt-out")
      .onChange(of: suppressed) { _, value in
        if value {
          _ = history.pending()
        }
      }
    Button("What’s new") { showAll = true }
      .accessibilityIdentifier("announcements-open")
      .disabled(history.pages.isEmpty)
      .sheet(isPresented: $showAll) {
        FeatureAnnouncementSheet(pages: history.pages, didDisplay: history.didDisplay)
      }
  }
}
