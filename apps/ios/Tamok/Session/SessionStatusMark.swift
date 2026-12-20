import SwiftUI
import TamokClient
import TamokProtocol

/// The session's state on the agent mark in the title capsule (TAM-150), in the inbox's colours: a thin ring that
/// breathes while the agent works, a steady ring when it needs you or failed, and a static check for done. An
/// uncertain (heuristic) status adds a question-mark badge; Differentiate Without Color adds the state's symbol.
/// Reduce Motion keeps the working ring steady. It is the header's status element for VoiceOver and the UI tests
/// (`session-status`), as the free-standing dot was; the title capsule's own label names the state as well.
struct SessionStatusMark: View {
  let state: SessionState
  let uncertain: Bool
  let mark: AgentIdentity.Mark
  let installed: CGImage?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

  /// The ring's colour, or none for states that ask nothing of the user.
  static func ring(for state: SessionState) -> Color? {
    switch state {
    case .working: Palette.working
    case .needsYou: Palette.needsYou
    case .failed: Palette.failed
    case .done, .idle, .unknown: nil
    }
  }

  /// Only a working agent's ring moves, and not with Reduce Motion.
  static func breathes(_ state: SessionState, reduceMotion: Bool) -> Bool {
    state == .working && !reduceMotion
  }

  var body: some View {
    AgentMarkImage(mark: mark, installed: installed)
      .padding(3)
      .overlay {
        if let color = Self.ring(for: state) {
          ring(color)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if state == .done || (differentiate && !uncertain) {
          badge(StatusStyle.symbol(for: state), color: StatusStyle.color(for: state))
        }
      }
      .overlay(alignment: state == .done ? .topTrailing : .bottomTrailing) {
        if uncertain {
          badge("questionmark.circle.fill", color: Palette.inkSecondary)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(StatusStyle.label(for: state))
      .accessibilityValue(uncertain ? "Status uncertain" : "")
      .accessibilityIdentifier("session-status")
  }

  @ViewBuilder private func ring(_ color: Color) -> some View {
    let circle = Circle().strokeBorder(color, lineWidth: 1.75)
    if Self.breathes(state, reduceMotion: reduceMotion) {
      // About 1.5 s per breath: 0.75 s out, 0.75 s back.
      circle.phaseAnimator([1.0, 0.3]) { ring, opacity in
        ring.opacity(opacity)
      } animation: { _ in
        .easeInOut(duration: 0.75)
      }
    } else {
      circle
    }
  }

  private func badge(_ symbol: String, color: Color) -> some View {
    Image(systemName: symbol)
      .font(.system(size: 9, weight: .bold))
      .foregroundStyle(color)
      .background(Palette.card, in: .circle)
      .offset(x: 2, y: 2)
  }
}
