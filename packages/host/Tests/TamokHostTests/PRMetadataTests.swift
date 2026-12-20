import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PRMetadataTests {
  @Test func cachedBadgeIncludesDescriptionAndReviewMetadata() throws {
    let badge = try #require(PullRequestParser.badge(Fixture.data("synthetic/gh/ci-metadata.json")))
    let encoded = try WireCoding.wireEncoder().encode(badge)
    let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    let metadata = try #require(object["metadata"] as? [String: Any])
    let expectedBody = "## Summary\n\nFix **checkout** and keep [the notes](https://example.com/notes) read-only.\n\n"
      + "- Add regression coverage\n- Retry safely"
    #expect(metadata["body"] as? String == expectedBody)
    #expect(metadata["labels"] as? [String] == ["bug", "iOS"])
    #expect(metadata["author"] as? String == "octocat")
    #expect(metadata["baseBranch"] as? String == "main")
    #expect(metadata["headBranch"] as? String == "fix/checkout")
    #expect(metadata["reviewDecision"] as? String == "changesRequested")
  }

  @Test func descriptionUsesAUTF8ByteCapAndMetadataIsBounded() throws {
    let body = String(repeating: "a", count: 20 * 1024 - 1) + "🧪more"
    let data = JSONTest.data([
      "number": 22, "state": "OPEN", "body": body,
      "labels": Array(repeating: ["name": String(repeating: "l", count: 200)], count: 40),
      "author": ["login": String(repeating: "a", count: 200)],
      "baseRefName": String(repeating: "b", count: 300),
      "headRefName": String(repeating: "h", count: 300),
    ])
    let metadata = try #require(PullRequestParser.badge(data)?.metadata)
    #expect(metadata.body?.utf8.count == 20 * 1024 - 1)
    #expect(metadata.bodyTruncated == true)
    #expect(metadata.body?.contains("�") == false)
    #expect(metadata.labels?.count == 32)
    #expect(metadata.labels?.allSatisfy { $0.count == 80 } == true)
    #expect(metadata.author?.count == 80)
    #expect(metadata.baseBranch?.count == 200 && metadata.headBranch?.count == 200)
  }

  @Test func reviewDecisionsAndMissingMetadataStayDistinct() throws {
    for (value, expected) in [
      ("APPROVED", PullRequestMetadata.ReviewDecision.approved),
      ("CHANGES_REQUESTED", .changesRequested),
      ("REVIEW_REQUIRED", .reviewRequired),
      ("NEW_STATE", .unknown),
    ] {
      let data = JSONTest.data(["number": 22, "state": "OPEN", "reviewDecision": value])
      #expect(PullRequestParser.badge(data)?.metadata?.reviewDecision == expected)
    }
    let absent = JSONTest.data(["number": 22, "state": "OPEN"])
    #expect(PullRequestParser.badge(absent)?.metadata == nil)
    let empty = JSONTest.data(["number": 22, "state": "OPEN", "reviewDecision": "", "body": ""])
    let metadata = try #require(PullRequestParser.badge(empty)?.metadata)
    #expect(metadata.reviewDecision == nil)
    #expect(metadata.body == "" && metadata.bodyTruncated == false)
  }
}
