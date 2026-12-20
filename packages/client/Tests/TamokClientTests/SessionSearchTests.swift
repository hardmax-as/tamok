import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionSearchTests {
  private final class Reads {
    var queries: [String] = []
    var scopes: [AgentSearchScope] = []
    var replies: [CheckedContinuation<AgentSearchPage, Never>] = []

    func read(_ query: String, scope: AgentSearchScope) async -> AgentSearchPage {
      queries.append(query)
      scopes.append(scope)
      return await withCheckedContinuation { replies.append($0) }
    }

    func finish(_ index: Int, name: String) {
      replies[index].resume(returning: AgentSearchPage(enabled: true, indexLocation: name, results: []))
    }
  }

  @Test func typingDebouncesAndScopeChangesDiscardAnOlderReply() async throws {
    let model = SessionSearchModel(delay: .milliseconds(20))
    let reads = Reads()
    model.search("che", scope: .all, read: reads.read)
    model.search("checkout", scope: .all, read: reads.read)
    try await until { reads.queries.count == 1 }
    model.search("checkout", scope: .project("/shop"), read: reads.read)
    try await until { reads.queries.count == 2 }
    #expect(reads.queries == ["checkout", "checkout"])
    #expect(reads.scopes == [.all, .project("/shop")])
    reads.finish(1, name: "new")
    try await until { model.page?.indexLocation == "new" }
    reads.finish(0, name: "old")
    await Task.yield()
    #expect(model.page?.indexLocation == "new")
    model.cancel()
    #expect(model.page == nil)
  }

  @Test func anEmptyPartialPageOffersRefreshBeforeReportingNoMatches() async throws {
    let model = SessionSearchModel(delay: .zero)
    for incomplete in [true, false] {
      model.search("checkout", scope: .all) { _, _ in
        var page = AgentSearchPage(enabled: true, indexLocation: "/fixture", results: [])
        page.stillIndexing = incomplete
        return page
      }
      try await until { model.page != nil }
      #expect(model.resultsNotice(for: "checkout") == (incomplete
          ? "Still indexing. Search results are incomplete." : "No matching conversations"))
    }
  }

  @Test func searchIsBoundedAndSnippetsAreInert() {
    let model = SessionSearchModel()
    model.search(String(repeating: "ø", count: 129), scope: .all) { _, _ in
      Issue.record("An oversized query reached the host.")
      return AgentSearchPage(enabled: false, indexLocation: "", results: [])
    }
    #expect(model.message != nil)
    let rendered = SessionSearchResultRow.highlight(
      PlainText.preview("\u{1B}[31mCheckout\u{1B}[0m and CHECKOUT"),
      query: "checkout"
    )
    #expect(String(rendered.characters) == "Checkout and CHECKOUT")
    #expect(rendered.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count == 2)
    let punctuated = SessionSearchResultRow.highlight("Checkout: receipt", query: "checkout receipt")
    #expect(punctuated.runs.filter { $0.inlinePresentationIntent == .stronglyEmphasized }.count == 2)
  }

  private func until(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !ready() {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}
