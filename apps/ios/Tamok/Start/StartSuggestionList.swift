import SwiftUI
import TamokClient

/// A few first prompts under an empty brief. A tap fills the brief and starts nothing.
struct StartSuggestionList: View {
  @Bindable var model: StartSessionModel

  var body: some View {
    let suggestions = StartSuggestions.make(
      repo: model.repo, path: model.path, newWorktree: model.newWorktree, branch: model.branch
    )
    ForEach(Array(suggestions.enumerated()), id: \.offset) { index, suggestion in
      Button {
        model.brief = suggestion
      } label: {
        Label {
          Text(verbatim: suggestion).font(.hanken(.footnote))
        } icon: {
          Image(systemName: "sparkles")
        }
      }
      .accessibilityIdentifier("start-suggestion-\(index)")
    }
  }
}
