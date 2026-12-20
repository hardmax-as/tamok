import SwiftUI
import TamokProtocol

/// The Terminal and Changes banner opens the full request before the user can allow it (TAM-54).
struct ApprovalBanner: View {
  let permission: PermissionRequest
  let agent: String
  /// The session's source can answer prompts from the phone.
  let answerable: Bool
  /// Connected and not already answering.
  let canAnswer: Bool
  let allow: (PermissionRequest) -> Void
  let deny: () -> Void
  let open: () -> Void
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @State private var review: PermissionRequest?

  static func title(_ permission: PermissionRequest, agent: String) -> String {
    permission.kind == .question
      ? "\(AgentStyle.name(for: agent)) asks a question"
      : "Needs approval: \(permission.tool)"
  }

  var body: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 8) {
          text
          actions
        }
      } else {
        HStack(spacing: 10) {
          text
          Spacer(minLength: 4)
          actions
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Palette.needsYou.opacity(0.13))
    // It floats over the pane under the session header (TAM-170), so it is a glass card with the needs-you edge.
    .glassSurface(radius: 14, edge: Palette.needsYou)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("approval-banner")
    .sheet(item: $review) { request in
      ApprovalReview(permission: request, canAnswer: canAnswer && permission == request) {
        review = nil
        allow(request)
      }
    }
    .onChange(of: permission) { review = nil }
  }

  private var subtitle: String {
    permission.requiresMacReview ? "Open the live terminal to review the complete request." : permission.summary
  }

  private var text: some View {
    Button(action: open) {
      HStack(spacing: 8) {
        Image(systemName: permission.kind == .question ? "questionmark.bubble.fill" : "hand.raised.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(Palette.needsYou)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: Self.title(permission, agent: agent))
            .font(.hanken(.footnote, weight: .bold))
            .foregroundStyle(Palette.ink)
          Text(verbatim: subtitle)
            .font(.mono(.caption2))
            .foregroundStyle(Palette.inkSecondary)
            .lineLimit(2)
        }
      }
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(Self.title(permission, agent: agent)). \(subtitle)"))
    .accessibilityHint("Opens the approval request in Chat")
    .accessibilityIdentifier("approval-banner-open")
  }

  @ViewBuilder private var actions: some View {
    if permission.kind == .toolUse, answerable {
      HStack(spacing: 8) {
        Button(role: .destructive, action: deny) { Text("Deny") }
          .buttonStyle(CompactPill(kind: .destructive))
          .accessibilityIdentifier("approval-banner-deny")
        Button("Review") { review = permission }
          .buttonStyle(CompactPill(kind: .primary))
          .accessibilityIdentifier("approval-banner-review")
      }
      .disabled(!canAnswer)
    } else {
      Button(action: open) { Text(permission.kind == .question ? "Answer" : "Open") }
        .buttonStyle(CompactPill(kind: .secondary))
        .accessibilityIdentifier("approval-banner-chat")
    }
  }
}

/// The action follows the complete command in the same scroll view, including at accessibility sizes.
struct ApprovalReview: View {
  let permission: PermissionRequest
  let canAnswer: Bool
  let allow: () -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Text(verbatim: permission.summary)
            .font(.hanken(.title3, weight: .bold))
          if permission.requiresMacReview {
            IncompleteApprovalNotice()
          }
          Text(verbatim: permission.detail)
            .font(.mono(.body))
            .textSelection(.enabled)
          Button("Allow", action: allow)
            .buttonStyle(.pill)
            .disabled(!canAnswer || permission.requiresMacReview)
            .accessibilityIdentifier("approval-review-allow")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
      }
      .navigationTitle("Review \(permission.tool)")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      }
    }
  }
}

/// A small pill for the banner: the approval card's colours at a footnote size, with a 44 pt tall tap target.
private struct CompactPill: ButtonStyle {
  let kind: PillButtonStyle.Kind
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.hanken(.footnote, weight: .semibold))
      .lineLimit(1)
      .foregroundStyle(kind == .primary ? Palette.onInk : kind == .destructive ? Palette.failed : Palette.ink)
      .padding(.horizontal, 14)
      .padding(.vertical, 7)
      .background(kind == .primary ? Palette.ink : Palette.card, in: .capsule)
      .overlay {
        if kind != .primary {
          Capsule().strokeBorder(Palette.controlBorder, lineWidth: 1)
        }
      }
      .frame(minHeight: 44)
      .contentShape(.rect)
      .opacity(isEnabled ? 1 : 0.4)
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
  }
}
