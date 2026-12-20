import Foundation
import TamokProtocol

/// One demo worktree for the Changes tab (TAM-23). Fictional files only.
nonisolated struct DemoWorktree {
  var branch: String
  var upstream: BranchComparison?
  var defaultBranch: BranchComparison?
  var isDefaultBranch = false
  var files: [ChangedFile]
  var diffs: [String: [DiffLine]]
  var pullRequest: PullRequestDetail?
  /// The branch's latest commit, which a demo commit replaces.
  var head: CommitSummary? = CommitSummary(hash: "9c41e07", subject: "Start from main")
  /// The "Whole PR" view (TAM-54): what the branch's commits changed since it left main.
  var committed: [BranchDiffFile] = []

  func branchDiff(sessionId: String, at now: Date) -> BranchDiff {
    BranchDiff(
      sessionId: sessionId,
      branch: branch,
      baseRef: defaultBranch?.ref ?? "origin/main",
      mergeBase: "9c41e07d2b6a",
      commits: defaultBranch?.ahead ?? 0,
      files: committed,
      capturedAt: now
    )
  }

  /// Every demo file's version: nothing in the demo edits a file after it is listed.
  static let version = "demo-1"

  func changes(sessionId: String, at now: Date) -> WorktreeChanges {
    WorktreeChanges(
      sessionId: sessionId,
      branch: branch,
      upstream: upstream,
      defaultBranch: defaultBranch,
      isDefaultBranch: isDefaultBranch,
      files: files.map { file in
        var file = file
        file.version = file.version ?? Self.version
        return file
      },
      pullRequest: pullRequest,
      head: head,
      capturedAt: now
    )
  }
}

nonisolated extension DemoScript {
  /// "Fix login redirect loop" has a dirty worktree with three files and an open PR whose CI runs;
  /// "Write release notes" works on main, so its commit box asks for the second confirmation.
  static func worktrees() -> [String: DemoWorktree] {
    [
      "demo-auth": DemoWorktree(
        branch: "fix/login-redirect",
        upstream: BranchComparison(ref: "origin/fix/login-redirect", ahead: 1, behind: 0),
        defaultBranch: BranchComparison(ref: "origin/main", ahead: 3, behind: 1),
        files: [
          ChangedFile(path: "src/auth/redirect.test.ts", status: .untracked),
          ChangedFile(path: "src/auth/redirect.ts", status: .modified, additions: 6, deletions: 2),
          ChangedFile(path: "src/legacy/loginLoop.ts", status: .deleted, additions: 0, deletions: 4),
        ],
        diffs: [
          "src/auth/redirect.ts": redirectDiff,
          "src/auth/redirect.test.ts": redirectTestDiff,
          "src/legacy/loginLoop.ts": loginLoopDiff,
        ],
        pullRequest: PullRequestDetail(
          number: 128,
          title: "Fix login redirect loop",
          state: .open,
          checks: .pending,
          checkRuns: [
            PullRequestCheck(name: "e2e", state: .pending),
            PullRequestCheck(name: "lint", state: .passing),
            PullRequestCheck(name: "unit", state: .passing),
          ],
          baseBranch: "main",
          url: "https://github.com/example/webshop/pull/128"
        ),
        committed: wholePullRequest
      ),
      "demo-notes": DemoWorktree(
        branch: "main",
        upstream: BranchComparison(ref: "origin/main", ahead: 0, behind: 0),
        isDefaultBranch: true,
        files: [ChangedFile(path: "CHANGELOG.md", status: .modified, additions: 3, deletions: 0)],
        diffs: ["CHANGELOG.md": changelogDiff]
      ),
    ]
  }

  private static func lines(_ hunk: String, old: Int, new: Int, _ body: [String]) -> [DiffLine] {
    var result = [DiffLine(kind: .hunk, text: hunk)]
    var (oldLine, newLine) = (old, new)
    for line in body {
      let text = String(line.dropFirst(2))
      switch line.first {
      case "+":
        result.append(DiffLine(kind: .added, text: text, newLine: newLine))
        newLine += 1
      case "-":
        result.append(DiffLine(kind: .removed, text: text, oldLine: oldLine))
        oldLine += 1
      default:
        result.append(DiffLine(kind: .context, text: text, oldLine: oldLine, newLine: newLine))
        oldLine += 1
        newLine += 1
      }
    }
    return result
  }

  static let redirectDiff = lines("@@ -8,9 +8,13 @@ export function afterSignIn(req, res) {", old: 8, new: 8, [
    "  export function afterSignIn(req, res) {",
    "    const user = req.session.user",
    "-   const next = req.query.next || '/login'",
    "-   return res.redirect(next)",
    "+   // Never send a signed-in user back to the login page.",
    "+   const next = safeNext(req.query.next)",
    "+   return res.redirect(next === '/login' ? '/' : next)",
    "+ }",
    "+",
    "+ function safeNext(value) {",
    "+   return typeof value === 'string' && value.startsWith('/') ? value : '/'",
    "  }",
  ])

  static let redirectTestDiff = lines("@@ -0,0 +1,8 @@", old: 0, new: 1, [
    "+ import { afterSignIn } from './redirect'",
    "+",
    "+ test('a signed-in user never lands on /login', () => {",
    "+   const res = { redirect: jest.fn() }",
    "+   afterSignIn({ session: { user: 'ada' }, query: { next: '/login' } }, res)",
    "+   expect(res.redirect).toHaveBeenCalledWith('/')",
    "+ })",
    "+ // 42 more lines",
  ])

  static let loginLoopDiff = lines("@@ -1,4 +0,0 @@", old: 1, new: 0, [
    "- // Old workaround for the redirect loop.",
    "- export function breakLoop(res) {",
    "-   return res.redirect('/login?retry=1')",
    "- }",
  ])

  /// PR #128's three commits: a session helper, the redirect it calls, and a note in the docs.
  static let wholePullRequest = [
    BranchDiffFile(
      file: ChangedFile(path: "docs/auth.md", status: .modified, additions: 2, deletions: 0),
      lines: [DiffLine(kind: .meta, text: "diff --git a/docs/auth.md b/docs/auth.md")]
        + lines("@@ -4,3 +4,5 @@ ## Signing in", old: 4, new: 4, [
          "  After signing in, the user lands on `next`.",
          "+ `next` must be a path on this site; anything else",
          "+ goes to the home page.",
          "  ",
        ])
    ),
    BranchDiffFile(
      file: ChangedFile(path: "src/auth/redirect.ts", status: .modified, additions: 3, deletions: 1),
      lines: [DiffLine(kind: .meta, text: "diff --git a/src/auth/redirect.ts b/src/auth/redirect.ts")]
        + lines("@@ -1,4 +1,6 @@", old: 1, new: 1, [
          "+ import { currentUser } from './session'",
          "+",
          "  export function afterSignIn(req, res) {",
          "-   const user = req.session.user",
          "+   const user = currentUser(req)",
          "    const next = req.query.next || '/login'",
        ])
    ),
    BranchDiffFile(
      file: ChangedFile(path: "src/auth/session.ts", status: .added, additions: 4, deletions: 0),
      lines: [
        DiffLine(kind: .meta, text: "diff --git a/src/auth/session.ts b/src/auth/session.ts"),
        DiffLine(kind: .meta, text: "new file mode 100644"),
      ] + lines("@@ -0,0 +1,4 @@", old: 0, new: 1, [
        "+ // The signed-in user, or null.",
        "+ export function currentUser(req) {",
        "+   return req.session?.user ?? null",
        "+ }",
      ])
    ),
  ]

  static let changelogDiff = lines("@@ -1,3 +1,6 @@", old: 1, new: 1, [
    "  # Changelog",
    "+",
    "+ ## 2.4.0",
    "+ - Sign-in no longer loops back to the login page.",
    "  ",
    "  ## 2.3.1",
  ])
}
