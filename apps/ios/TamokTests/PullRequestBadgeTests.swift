import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PullRequestBadgeTests {
  @Test func voiceOverNamesTheStateAndFailingCount() {
    #expect(PullRequestBadgeView.label(PullRequestBadge(number: 22, state: .open, checks: .failing, failingCount: 1))
      == "Pull request 22, open, checks failing, 1 check")
    #expect(PullRequestBadgeView.label(PullRequestBadge(number: 22, state: .open, checks: .failing, failingCount: 2))
      == "Pull request 22, open, checks failing, 2 checks")
    #expect(PullRequestBadgeView.label(PullRequestBadge(number: 22, state: .draft, checks: .pending))
      == "Pull request 22, draft, checks running")
    #expect(PullRequestBadgeView.label(PullRequestBadge(number: 22, state: .merged, checks: .passing))
      == "Pull request 22, merged, checks passing")
  }

  @Test func descriptionMarkdownIsBoundedAndHasNoActiveLinksOrImages() {
    let source = "## Summary\n\n**Safe** [notes](https://example.com) ![image](https://example.com/image.png)\n"
      + String(repeating: "More text. ", count: 100)
    let preview = PullRequestDescription.markdown(source, expanded: false)
    let full = PullRequestDescription.markdown(source, expanded: true)
    #expect(preview.characters.count <= PullRequestDescription.previewCharacters)
    #expect(full.characters.count > preview.characters.count)
    #expect(String(full.characters).contains("Summary"))
    #expect(!String(full.characters).contains("**Safe**"))
    #expect(full.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
  }

  @Test func reviewStatesHaveReadableLabels() {
    #expect(PullRequestSheet.reviewLabel(.approved) == "Approved")
    #expect(PullRequestSheet.reviewLabel(.changesRequested) == "Changes requested")
    #expect(PullRequestSheet.reviewLabel(.reviewRequired) == "Review required")
    #expect(PullRequestSheet.reviewLabel(.unknown) == "Review status unavailable")
  }
}
