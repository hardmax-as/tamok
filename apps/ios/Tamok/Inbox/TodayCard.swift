import SwiftUI
import TamokClient
import TamokProtocol

/// The pages of the Today card, in swipe order.
nonisolated enum TodayPage: String, CaseIterable, Identifiable, Sendable {
  case today
  case earnings

  var id: Self {
    self
  }

  var title: String {
    switch self {
    case .today: "Today"
    case .earnings: "Earnings"
    }
  }

  static func available(hasEarnings: Bool) -> [TodayPage] {
    hasEarnings ? [.today, .earnings] : [.today]
  }

  /// The page to show: the user's last choice if it is available, otherwise Today. A missing page does not
  /// overwrite the choice, so Earnings comes back when the host sends earnings again.
  static func resolve(stored: String, available: [TodayPage]) -> TodayPage {
    TodayPage(rawValue: stored).flatMap { available.contains($0) ? $0 : nil } ?? .today
  }
}

/// Daily activity across machines, with an earnings page when a host reports it.
struct TodayCard: View {
  let machines: [TodayMachine]
  let earnings: Earnings?
  let earningsReceivedAt: Date?
  var unsupportedEarningsVersion: Int?
  var allowsNjunisInvitation = false
  var paused = false
  var showsDisclosureHeader = true
  var onCollapse: (() -> Void)?
  @AppStorage(InboxStorageKey.todayCardExpanded) private var expanded = false
  @State private var ticker = TickerState()
  @AppStorage("todayCardPage") private var storedPage = TodayPage.today.rawValue
  @State private var position = ScrollPosition(idType: TodayPage.self)
  @State private var progress = TodayPagerProgress()
  @State private var flipped: TodayPage?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.scenePhase) private var scenePhase

  private var timersActive: Bool {
    !paused && scenePhase == .active
  }

  private var ink: GlassCardInk {
    reduceTransparency ? .solid : .glass
  }

  private var pages: [TodayPage] {
    TodayPage.available(
      hasEarnings: earningsReceivedAt != nil && (earnings != nil || unsupportedEarningsVersion != nil)
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if showsDisclosureHeader {
        PeriodicRefresh(interval: 30, active: timersActive) { date in
          let summary = TodaySummary.combined(machines.map { $0.summary(at: date) })
          let reading = earnings.flatMap { earnings in
            earningsReceivedAt.flatMap { ticker.reading(earnings, receivedAt: $0, at: date) }
          }
          TodayDisclosure(summary: summary, earnings: reading, expanded: $expanded, ink: ink)
        }
      }
      if expanded || !showsDisclosureHeader {
        pager
        if allowsNjunisInvitation, earningsReceivedAt == nil {
          PeriodicRefresh(interval: 60, active: timersActive) { date in
            let summary = TodaySummary.combined(machines.map { $0.summary(at: date) })
            NjunisInvitation(seconds: summary.agentTime, now: date, ink: ink)
          }
        }
      }
    }
    .todayGlass(paused: paused)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("today-card")
  }

  private var pager: some View {
    let pages = pages
    let current = TodayPage.resolve(stored: storedPage, available: pages)
    return VStack(alignment: .leading, spacing: 10) {
      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: 0) {
          ForEach(pages) { page in
            face(page)
              .padding(.horizontal, 18)
              .containerRelativeFrame(.horizontal)
          }
        }
        .scrollTargetLayout()
      }
      .scrollTargetBehavior(.paging)
      .scrollIndicators(.hidden)
      .scrollPosition($position, anchor: .center)
      .onScrollPhaseChange { _, phase, context in
        if phase == .idle {
          let dragged = progress.isDragging
          let sample = TodayPagerGeometry(context.geometry, count: pages.count)
          if let page = progress.settled(sample, pages: pages) {
            if !dragged || page != current {
              storedPage = page.rawValue
            }
          } else if dragged {
            restorePage()
          }
        } else {
          progress.scrolling(phase, pages: pages)
        }
      }
      .onScrollGeometryChange(for: TodayPagerGeometry.self) {
        TodayPagerGeometry($0, count: pages.count)
      } action: { old, new in
        if let page = progress.moved(new, pages: pages) {
          storedPage = page.rawValue
        } else if !progress.isDragging, old.width != new.width || old.contentWidth != new.contentWidth {
          restorePage()
        }
      }
      .onChange(of: pages, initial: true) { _, available in
        if let tap = progress.pendingTap, !available.contains(tap) {
          progress.pendingTap = nil
        }
        if let flipped, !available.contains(flipped) {
          self.flipped = nil
        }
        guard !progress.isDragging else { return }
        restorePage()
      }
      .onChange(of: storedPage) { _, _ in
        progress.pendingTap = nil
        flipped = nil
        guard !progress.isDragging else { return }
        restorePage()
      }
      ZStack {
        if pages.count > 1 {
          TodayPageDots(pages: pages, current: current, progress: progress, ink: ink, reduceMotion: crossFade) { page in
            flipped = nil
            if let settled = progress.tap(page, pages: pages) {
              storedPage = settled.rawValue
            }
            position.scrollTo(id: page, anchor: .center)
          }
          .frame(maxWidth: .infinity)
        }
        HStack {
          if let onCollapse {
            Button(action: onCollapse) {
              HStack(spacing: 4) {
                Image(systemName: "chevron.up")
                  .font(.system(size: 10, weight: .semibold))
                Text("Hide")
                  .font(.hanken(.caption, weight: .semibold))
              }
              .foregroundStyle(ink.primary)
              .frame(minHeight: 32)
              .padding(.horizontal, 18)
              .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Collapse Today")
            .accessibilityIdentifier("today-card-collapse")
          }
          Spacer(minLength: 0)
          Button("Details") { showBack(current) }
            .buttonStyle(.plain)
            .font(.hanken(.caption, weight: .semibold))
            .foregroundStyle(ink.primary)
            .frame(minHeight: 32)
            .padding(.horizontal, 18)
            .accessibilityLabel("Show \(current.title) details")
            .accessibilityIdentifier("today-card-details")
            .opacity(flipped == nil ? 1 : 0)
            .allowsHitTesting(flipped == nil)
            .accessibilityHidden(flipped != nil)
        }
      }
      .frame(maxWidth: .infinity)
    }
    .padding(.top, 16)
    .padding(.bottom, pages.count > 1 ? 10 : 16)
  }

  private var crossFade: Bool {
    #if DEBUG
      reduceMotion || UserDefaults.standard.bool(forKey: "TamokTestReduceMotion")
    #else
      reduceMotion
    #endif
  }

  private func showBack(_ page: TodayPage?) {
    withAnimation(.easeInOut(duration: crossFade ? 0.2 : 0.45)) { flipped = page }
  }

  @ViewBuilder private func face(_ page: TodayPage) -> some View {
    let back = flipped == page
    let motion = crossFade ? "fade" : "rotation"
    // The summary determines the page's size on both sides. Turning the card must not
    // move the grouping controls under a finger while the front and back are animating.
    content(page)
      .frame(maxHeight: .infinity, alignment: .topLeading)
      .contentShape(.rect)
      .onTapGesture { showBack(page) }
      .accessibilityAction(named: "Show details") { showBack(page) }
      .modifier(CardTurn(degrees: back && !crossFade ? -180 : 0))
      .opacity(back && crossFade ? 0 : 1)
      .allowsHitTesting(!back)
      .accessibilityHidden(back)
      .overlay(alignment: .topLeading) {
        if back {
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("\(page.title) details")
                .font(.hanken(.headline, weight: .bold))
                .accessibilityIdentifier("\(page.rawValue)-details-title-\(motion)")
              Spacer()
              Button("Done") { showBack(nil) }
                .buttonStyle(.plain)
                .font(.hanken(.subheadline, weight: .semibold))
                .accessibilityIdentifier("\(page.rawValue)-details-done")
            }
            ScrollView(.vertical) { details(page).frame(maxWidth: .infinity, alignment: .leading) }
          }
          .foregroundStyle(ink.primary)
          .contentShape(.rect)
          .onTapGesture { showBack(nil) }
          .transition(crossFade ? .opacity : .modifier(active: CardTurn(degrees: 180), identity: CardTurn(degrees: 0)))
        }
      }
  }

  @ViewBuilder private func details(_ page: TodayPage) -> some View {
    switch page {
    case .today: TodayDetails(machines: machines, ink: ink)

    case .earnings:
      if let earnings, let received = earningsReceivedAt, unsupportedEarningsVersion == nil {
        let expires = received.addingTimeInterval(EarningsTicker.maxExtrapolation)
        TimelineView(.explicit([received, expires])) { context in
          EarningsBreakdownView(earnings: earnings, live: earnings.daemonReachable && context.date < expires, ink: ink)
        }
        if earnings.perClient == nil, earnings.perRepo == nil {
          Text("No breakdown available")
        }
      } else {
        Text("No breakdown available")
      }
    }
  }

  @ViewBuilder private func content(_ page: TodayPage) -> some View {
    switch page {
    case .today:
      // Agent time counts up between host frames while an agent works.
      todayView
    case .earnings:
      if unsupportedEarningsVersion != nil {
        Label("Unsupported Njunis version", systemImage: "exclamationmark.circle")
          .font(.hanken(.headline, weight: .semibold))
          .foregroundStyle(ink.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityIdentifier("earnings-unsupported")
      } else if let earnings, let earningsReceivedAt {
        EarningsCard(earnings: earnings, receivedAt: earningsReceivedAt, ink: ink, paused: paused)
      }
    }
  }

  private var todayView: some View {
    PeriodicRefresh(interval: 30, active: timersActive) { date in
      TodayView(summary: TodaySummary.combined(machines.map { $0.summary(at: date) }), ink: ink)
    }
  }

  private func restorePage() {
    let target = progress.pendingTap ?? TodayPage.resolve(stored: storedPage, available: pages)
    position.scrollTo(id: target, anchor: .center)
  }
}

extension TodayCard {
  /// One machine's card (snapshot tests and previews): no per-machine breakdown.
  init(
    stats: TodayStats?,
    statsReceivedAt: Date?,
    earnings: Earnings?,
    earningsReceivedAt: Date?,
    allowsNjunisInvitation: Bool = false,
    progress: TodayPagerProgress = TodayPagerProgress()
  ) {
    self.init(
      machines: [TodayMachine(id: "host", name: "Host", stats: stats, receivedAt: statsReceivedAt)],
      earnings: earnings,
      earningsReceivedAt: earningsReceivedAt,
      allowsNjunisInvitation: allowsNjunisInvitation
    )
    _progress = State(initialValue: progress)
  }
}

private struct CardTurn: ViewModifier, Animatable {
  var degrees: Double
  var animatableData: Double {
    get { degrees }
    set { degrees = newValue }
  }

  func body(content: Content) -> some View {
    content
      .opacity(abs(degrees) < 90 ? 1 : 0)
      .rotation3DEffect(.degrees(degrees), axis: (x: 0, y: 1, z: 0), perspective: 0.65)
  }
}
