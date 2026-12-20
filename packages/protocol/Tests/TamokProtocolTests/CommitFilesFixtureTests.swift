import Foundation
@testable import TamokProtocol
import Testing

/// Commit what you saw: file versions, the versioned commit and the branch's latest commit. In their own file and
/// fixtures so other protocol additions do not touch them.
@Suite(.timeLimit(.minutes(5)))
struct CommitFilesFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let write = ClientFrame.commitFiles(
    requestId: "commit-2", sessionId: "zmx:supa-0001", message: "fix: one redirect",
    files: [CommitFile(path: "src/auth.ts", version: "120-1795795200.5-1795795200.5-881-33188")],
    confirmDefaultBranch: false
  )

  static let changes = ServerFrame.changes(WorktreeChanges(
    sessionId: "zmx:supa-0001", branch: "fix/login",
    files: [
      ChangedFile(path: "src/auth.ts", status: .modified, additions: 2, deletions: 1, version: "120-1-1-881-33188"),
      ChangedFile(path: "src/old.ts", status: .deleted, version: "absent"),
    ],
    head: CommitSummary(hash: "4f2a9c1", subject: "Start the login fix"),
    capturedAt: sampleDate
  ))

  @Test func theFramesMatchTheirFixtures() throws {
    try GoldenFixture.assert(Self.write, file: "client-commit-files.v1.json")
    try GoldenFixture.assert(Self.changes, file: "server-changes-versions.v1.json")
  }

  @Test func olderHostsSendNoVersionsAndNoHead() throws {
    let json = Data("""
    {"sessionId":"s","branch":"b","isDefaultBranch":false,"conflicted":false,"totalFiles":1,
     "files":[{"path":"a","status":"modified","staged":false}],"capturedAt":"2026-11-27T16:00:00Z"}
    """.utf8)
    let changes = try WireCoding.decoder().decode(WorktreeChanges.self, from: json)
    #expect(changes.head == nil)
    #expect(changes.files.first?.version == nil)
  }

  @Test func olderHostsCanReadTheRequestIdOfTheUnknownWrite() throws {
    let encoded = try WireCoding.wireEncoder().encode(Self.write)
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "commit-2")
  }
}
