import SwiftUI

/// Uses the same read-only Markdown renderer as file previews: no images or active links.
struct PullRequestDescription: View {
  let bodyText: String
  let truncated: Bool
  @State private var expanded = false
  static let previewCharacters = 600

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(Self.markdown(bodyText, expanded: expanded))
        .font(.hanken(.body))
        .textSelection(.enabled)
        .accessibilityIdentifier("pr-description")
      if bodyText.count > Self.previewCharacters {
        Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
          .accessibilityIdentifier("pr-description-more")
      }
      if truncated {
        Text("Description limited to 20 KB. Open in GitHub to read the rest.")
          .font(.hanken(.caption))
          .foregroundStyle(Palette.inkSecondary)
      }
    }
  }

  static func markdown(_ text: String, expanded: Bool) -> AttributedString {
    MarkdownPreview.attributed(expanded ? text : String(text.prefix(previewCharacters)))
  }
}
