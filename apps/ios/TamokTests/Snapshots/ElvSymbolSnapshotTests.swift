import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct ElvSymbolSnapshotTests {
  @Test func assetsAreSymbols() {
    for symbol in ElvSymbol.allCases {
      #expect(UIImage(named: symbol.rawValue)?.isSymbolImage == true)
    }
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func badges(appearance: TamokSnapshot.Appearance) {
    let states: [PullRequestBadge.State] = [.open, .merged, .closed, .draft, .unknown]
    let checks: [PullRequestBadge.Checks] = [.passing, .pending, .failing, .unknown]
    let scene = VStack(spacing: 10) {
      HStack {
        ElvSymbol.branch.image().font(.caption2.weight(.semibold))
        Image(systemName: StatusStyle.symbol(for: .idle))
      }
      .foregroundStyle(Palette.inkSecondary)
      HStack {
        ForEach(states, id: \.self) { state in
          PullRequestBadgeView(sessionId: "sample", badge: PullRequestBadge(number: 1, state: state))
        }
      }
      HStack {
        ForEach(checks, id: \.self) { check in
          PullRequestBadgeView(sessionId: "sample", badge: PullRequestBadge(
            number: 1, state: .open, checks: check, failingCount: check == .failing ? 2 : nil
          ))
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.page)
    .environment(\._accessibilityReduceMotion, true)
    TamokSnapshot.assert(scene, named: appearance.rawValue, appearance: appearance, height: 112)
  }
}
