import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct RostaLayoutAndSplitTests {
  @Test func parserHandlesLayoutAndSplitSubcommands() throws {
    #expect(try RostaCommandLine.parse(["layout", "save", "dev", "api", "web"]) == .layout(
      .save(name: "dev", axis: .horizontal, sessions: ["api", "web"])
    ))
    #expect(try RostaCommandLine.parse(["layout", "save", "--vertical", "stack", "a", "b"]) == .layout(
      .save(name: "stack", axis: .vertical, sessions: ["a", "b"])
    ))
    #expect(try RostaCommandLine.parse(["layout", "restore", "dev", "--attach"]) == .layout(
      .restore(name: "dev", attach: true)
    ))
    #expect(try RostaCommandLine.parse(["layout", "ls", "--json"]) == .layout(.list(json: true)))
    #expect(try RostaCommandLine.parse(["layout", "show", "dev"]) == .layout(.show(name: "dev")))
    #expect(try RostaCommandLine.parse(["layout", "rm", "dev"]) == .layout(.remove(name: "dev")))
    #expect(try RostaCommandLine.parse(["split", "--vertical", "--save", "pair", "s1", "s2"]) == .split(
      .init(axis: .vertical, sessions: ["s1", "s2"], layoutName: nil, saveAs: "pair")
    ))
    #expect(try RostaCommandLine.parse(["split", "--layout", "dev"]) == .split(
      .init(axis: .horizontal, sessions: [], layoutName: "dev", saveAs: nil)
    ))

    #expect(throws: RostaCommandLine.UsageError.self) {
      _ = try RostaCommandLine.parse(["split", "only-one"])
    }
    #expect(throws: RostaCommandLine.UsageError.self) {
      _ = try RostaCommandLine.parse(["layout", "unknown"])
    }
  }

  @Test func layoutGeometryComputesNonOverlappingSplitRects() throws {
    let panes = [
      RostaLayoutPane(session: "left", cwd: "/tmp/a"),
      RostaLayoutPane(session: "right", cwd: "/tmp/b"),
    ]
    let horizontal = try #require(RostaLayoutNode.balanced(axis: .horizontal, panes: panes))
    let hRects = horizontal.layout(in: .init(x: 0, y: 0, width: 81, height: 24))
    #expect(hRects.count == 2)
    #expect(hRects[0].rect == .init(x: 0, y: 0, width: 40, height: 24))
    #expect(hRects[1].rect == .init(x: 41, y: 0, width: 40, height: 24))

    let vertical = try #require(RostaLayoutNode.balanced(axis: .vertical, panes: panes))
    let vRects = vertical.layout(in: .init(x: 0, y: 0, width: 80, height: 25))
    #expect(vRects[0].rect == .init(x: 0, y: 0, width: 80, height: 12))
    #expect(vRects[1].rect == .init(x: 0, y: 13, width: 80, height: 12))
  }

  @Test func layoutStorePersistsListsRemovesAndRejectsTraversalNames() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let root = try #require(RostaCreate.canonicalParentPath(for: temp.url.appending(path: "rosta").path))
    let node = try #require(RostaLayoutNode.balanced(axis: .horizontal, panes: [
      RostaLayoutPane(session: "agent-1", cwd: "/tmp/work", labels: ["role": "lead"]),
      RostaLayoutPane(session: "agent-2", cwd: "/tmp/work", command: ["zsh"]),
    ]))
    let doc = RostaLayoutDocument(name: "workspace_dev", root: node)
    try RostaLayoutStore.save(doc, in: root)

    let loaded = try RostaLayoutStore.load(name: "workspace_dev", in: root)
    #expect(loaded.name == "workspace_dev")
    #expect(loaded.root.panes.map(\.session) == ["agent-1", "agent-2"])
    #expect(loaded.root.panes[0].labels == ["role": "lead"])

    let listed = try RostaLayoutStore.list(in: root)
    #expect(listed.map(\.name) == ["workspace_dev"])

    #expect(throws: RostaError.self) {
      _ = try RostaLayoutStore.load(name: "../escape", in: root)
    }

    try RostaLayoutStore.remove(name: "workspace_dev", in: root)
    #expect(try RostaLayoutStore.list(in: root).isEmpty)
  }

  @Test func compositorRendersHeadersDividersAndActiveIndicator() {
    let panes = [
      RostaSplitCompositor.PaneFrame(
        name: "claude",
        rect: .init(x: 0, y: 0, width: 39, height: 10),
        lines: ["Ready"]
      ),
      RostaSplitCompositor.PaneFrame(
        name: "tests",
        rect: .init(x: 40, y: 0, width: 40, height: 10),
        lines: ["458 passed"]
      ),
    ]
    let rendered = RostaSplitCompositor.renderFrame(panes: panes, activeIndex: 1, columns: 80, rows: 12)
    #expect(rendered.contains("○ claude"))
    #expect(rendered.contains("● tests"))
    #expect(rendered.contains("│"))
    #expect(rendered.contains("458 passed"))
    #expect(rendered.contains("Ctrl-] Tab: next pane"))
  }
}
