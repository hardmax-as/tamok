#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Pure ANSI split-pane frame compositor used by `rosta split` and unit tests.
enum RostaSplitCompositor {
  struct PaneFrame: Equatable, Sendable {
    let name: String
    let rect: RostaLayoutNode.Rect
    let lines: [String]
  }

  /// Renders a complete multi-pane ANSI screen with crisp headers, box-drawing dividers, and active focus highlight.
  static func renderFrame(panes: [PaneFrame], activeIndex: Int, columns: Int, rows: Int) -> String {
    var out = "\u{1B}[?25l\u{1B}[2J\u{1B}[H"
    for (idx, pane) in panes.enumerated() {
      let active = idx == activeIndex
      let headerStyle = active ? "\u{1B}[1;30;46m" : "\u{1B}[2;37;40m"
      let title = String(" \(active ? "●" : "○") \(pane.name) ".prefix(max(1, pane.rect.width)))
      let pad = String(repeating: " ", count: max(0, pane.rect.width - title.count))
      out += "\u{1B}[\(pane.rect.y + 1);\(pane.rect.x + 1)H\(headerStyle)\(title)\(pad)\u{1B}[0m"
      let bodyRows = max(0, pane.rect.height - 1)
      let visible = Array(pane.lines.suffix(bodyRows))
      for row in 0 ..< bodyRows {
        let text = row < visible.count ? visible[row] : ""
        let clipped = String(text.prefix(max(1, pane.rect.width)))
        let fill = String(repeating: " ", count: max(0, pane.rect.width - clipped.count))
        out += "\u{1B}[\(pane.rect.y + 2 + row);\(pane.rect.x + 1)H\(clipped)\(fill)"
      }
      if pane.rect.x + pane.rect.width < columns {
        let dividerCol = pane.rect.x + pane.rect.width + 1
        for row in 0 ..< pane.rect.height {
          out += "\u{1B}[\(pane.rect.y + 1 + row);\(dividerCol)H\u{1B}[2m│\u{1B}[0m"
        }
      }
      if pane.rect.y + pane.rect.height < rows {
        let dividerRow = pane.rect.y + pane.rect.height + 1
        let bar = String(repeating: "─", count: max(1, pane.rect.width))
        out += "\u{1B}[\(dividerRow);\(pane.rect.x + 1)H\u{1B}[2m\(bar)\u{1B}[0m"
      }
    }
    let hint = " rosta Split · Ctrl-] Tab: next pane · Ctrl-] d: detach "
    let footerRow = max(1, rows)
    out += "\u{1B}[\(footerRow);1H\u{1B}[7m\(String(hint.prefix(columns)))\u{1B}[0m"
    return out
  }
}

/// Executes `rosta layout ...` and `rosta split ...` commands.
enum RostaLayoutCommands {
  struct RunContext {
    let dir: String
    let environment: [String: String]
    let executable: URL?
    let io: RostaIO
  }

  static func runLayout(
    _ subcommand: RostaCommandLine.LayoutSubcommand,
    environment: [String: String],
    executable: URL?,
    io: RostaIO
  ) async throws -> Int32 {
    let dir = try RostaCreate.resolveSessionsDirectory(environment: environment, executable: executable)
    let ctx = RunContext(dir: dir, environment: environment, executable: executable, io: io)
    switch subcommand {
    case let .save(name, axis, requestedSessions):
      return try await saveLayout(name: name, axis: axis, requested: requestedSessions, ctx: ctx)
    case let .restore(name, attach):
      return try await restoreLayout(name: name, attach: attach, ctx: ctx)
    case let .list(json):
      return try listLayouts(dir: dir, json: json, io: io)
    case let .show(name):
      let doc = try RostaLayoutStore.load(name: name, in: dir)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      encoder.dateEncodingStrategy = .iso8601
      try io.writeStdout(encoder.encode(doc) + Data("\n".utf8))
      return 0
    case let .remove(name):
      try RostaLayoutStore.remove(name: name, in: dir)
      try io.writeLine("removed \(name)")
      return 0
    }
  }

  static func runSplit(
    _ options: RostaCommandLine.SplitOptions,
    environment: [String: String],
    executable: URL?,
    io: RostaIO
  ) async throws -> Int32 {
    let sessionsDir = try RostaCreate.resolveSessionsDirectory(environment: environment, executable: executable)
    let root: RostaLayoutNode
    if let layoutName = options.layoutName {
      let doc = try RostaLayoutStore.load(name: layoutName, in: sessionsDir)
      root = doc.root
    } else {
      let panes = options.sessions.map { RostaLayoutPane(session: $0) }
      guard let built = RostaLayoutNode.balanced(axis: options.axis, panes: panes) else {
        throw RostaError("Cannot build split layout.")
      }
      root = built
      if let saveAs = options.saveAs {
        let doc = RostaLayoutDocument(name: saveAs, root: root)
        try RostaLayoutStore.save(doc, in: sessionsDir)
      }
    }
    return try await attachSplit(root: root, dir: sessionsDir, io: io)
  }

  private static func saveLayout(
    name: String,
    axis: RostaSplitAxis,
    requested: [String],
    ctx: RunContext
  ) async throws -> Int32 {
    try RostaLayoutStore.validateName(name)
    let directory = KeeperDirectory(path: ctx.dir)
    let endpoints = directory.scan(maxEndpoints: RostaCommandLine.maxScanSessions) ?? [:]
    let liveSessions = await RostaSession.listAll(endpoints, directory: directory)
    let liveByName = Dictionary(uniqueKeysWithValues: liveSessions.map { ($0.row.id, $0) })
    let targets = requested.isEmpty ? liveSessions.map(\.row.id) : requested
    guard !targets.isEmpty else {
      throw RostaError("No live sessions found to save in layout '\(name)'.")
    }
    let panes: [RostaLayoutPane] = targets.map { sessionName in
      if let live = liveByName[sessionName] {
        let meta = RostaMetadata.readPrivateJSON(
          RostaMetadata.SessionMeta.self,
          in: live.sessionDirectory,
          file: "meta.json"
        )
        return RostaLayoutPane(
          session: sessionName,
          cwd: live.cwd ?? meta?.cwd,
          shell: meta?.shell,
          command: meta?.command.flatMap { $0.isEmpty ? nil : [$0] } ?? [],
          labels: live.labels
        )
      }
      return RostaLayoutPane(session: sessionName)
    }
    guard let root = RostaLayoutNode.balanced(axis: axis, panes: panes) else {
      throw RostaError("Cannot save empty layout.")
    }
    let doc = RostaLayoutDocument(name: name, root: root)
    try RostaLayoutStore.save(doc, in: ctx.dir)
    try ctx.io.writeLine("saved \(name) (\(panes.count) pane\(panes.count == 1 ? "" : "s"))")
    return 0
  }

  private static func restoreLayout(name: String, attach: Bool, ctx: RunContext) async throws -> Int32 {
    let doc = try RostaLayoutStore.load(name: name, in: ctx.dir)
    let directory = KeeperDirectory(path: ctx.dir)
    let existing = directory.scan(maxEndpoints: RostaCommandLine.maxScanSessions) ?? [:]
    for pane in doc.root.panes {
      if existing[pane.session] != nil {
        try ctx.io.writeLine("alive\t\(pane.session)")
        continue
      }
      let safeCwd: String? = pane.cwd.flatMap { path in
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue ? path : nil
      }
      let options = RostaCreate.Options(
        name: pane.session,
        cwd: safeCwd,
        labels: pane.labels.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) },
        shell: pane.shell,
        command: pane.command
      )
      try await RostaCreate.createSession(
        options: options,
        sessionsDirectory: ctx.dir,
        environment: ctx.environment,
        hostExecutable: ctx.executable
      )
      try ctx.io.writeLine("restored\t\(pane.session)")
    }
    if attach {
      return try await attachSplit(root: doc.root, dir: ctx.dir, io: ctx.io)
    }
    return 0
  }
}

private extension RostaLayoutCommands {
  static func listLayouts(dir: String, json: Bool, io: RostaIO) throws -> Int32 {
    let docs = try RostaLayoutStore.list(in: dir)
    if json {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      encoder.dateEncodingStrategy = .iso8601
      try io.writeStdout(encoder.encode(docs) + Data("\n".utf8))
      return 0
    }
    for doc in docs {
      let names = doc.root.panes.map(\.session).joined(separator: ", ")
      try io.writeLine("\(doc.name)\t\(doc.root.panes.count) panes\t\(names)")
    }
    return 0
  }

  /// Interactive split-pane multiplexer attaching concurrently to each pane's `tamok-keeper` socket.
  static func attachSplit(root: RostaLayoutNode, dir: String, io _: RostaIO) async throws -> Int32 {
    let terminal = try RostaTerminal()
    let directory = KeeperDirectory(path: dir)
    guard let endpoints = directory.scan(maxEndpoints: RostaCommandLine.maxScanSessions) else {
      throw RostaError("Cannot scan the private rosta session directory.")
    }
    var sessions: [RostaSession] = []
    for pane in root.panes {
      guard let ep = endpoints[pane.session],
            let session = await RostaSession.open(ep, name: pane.session, directory: directory)
      else {
        throw RostaError("Session '\(pane.session)' is not running. Run `rosta layout restore` first.")
      }
      sessions.append(session)
    }
    let dims = try terminal.dimensions()
    let cols = max(20, Int(dims[0]))
    let rows = max(6, Int(dims[1]))
    let rects = root.layout(in: RostaLayoutNode.Rect(x: 0, y: 0, width: cols, height: max(4, rows - 1)))
    try await runSplitLoop(sessions: sessions, rects: rects, cols: cols, rows: rows)
    return 0
  }

  private static func runSplitLoop(
    sessions: [RostaSession],
    rects: [(pane: RostaLayoutPane, rect: RostaLayoutNode.Rect)],
    cols: Int,
    rows: Int
  ) async throws {
    var saved = termios()
    guard tcgetattr(STDIN_FILENO, &saved) == 0 else { throw RostaError("Cannot read terminal mode.") }
    var raw = saved
    cfmakeraw(&raw)
    guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else { throw RostaError("Cannot enter raw mode.") }
    defer {
      writeStdoutString("\u{1B}[?25h\u{1B}[0m\u{1B}[?1049l")
      _ = tcsetattr(STDIN_FILENO, TCSANOW, &saved)
    }
    writeStdoutString("\u{1B}[?1049h")
    var active = 0
    var prefixPending = false
    while true {
      let frames = await captureFrames(sessions: sessions, rects: rects)
      writeStdoutString(RostaSplitCompositor.renderFrame(panes: frames, activeIndex: active, columns: cols, rows: rows))
      guard try await processSplitInput(sessions: sessions, active: &active, prefixPending: &prefixPending) else {
        return
      }
    }
  }

  private static func captureFrames(
    sessions: [RostaSession],
    rects: [(pane: RostaLayoutPane, rect: RostaLayoutNode.Rect)]
  ) async -> [RostaSplitCompositor.PaneFrame] {
    var frames: [RostaSplitCompositor.PaneFrame] = []
    for (idx, session) in sessions.enumerated() where idx < rects.count {
      let plain = await (try? session.readPlainScreen()) ?? ""
      frames.append(.init(
        name: session.row.id,
        rect: rects[idx].rect,
        lines: plain.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
      ))
    }
    return frames
  }

  private static func processSplitInput(
    sessions: [RostaSession],
    active: inout Int,
    prefixPending: inout Bool
  ) async throws -> Bool {
    var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    guard poll(&pfd, 1, 150) > 0 else { return true }
    var byte: UInt8 = 0
    guard PlatformC.read(STDIN_FILENO, &byte, 1) == 1 else { return true }
    if prefixPending {
      prefixPending = false
      if byte == UInt8(ascii: "d") || byte == 0x1D {
        return false
      }
      if byte == 0x09 || byte == UInt8(ascii: "n") {
        active = (active + 1) % max(1, sessions.count)
        return true
      }
      if byte == UInt8(ascii: "p") {
        active = (active - 1 + sessions.count) % max(1, sessions.count)
        return true
      }
    }
    if byte == 0x1D {
      prefixPending = true
      return true
    }
    try? await sessions[active].sendRawBytes(Data([byte]))
    return true
  }

  private static func writeStdoutString(_ text: String) {
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { buf in
      guard let base = buf.baseAddress else { return 0 }
      return PlatformC.write(STDOUT_FILENO, base, buf.count)
    }
  }
}

private extension RostaSession {
  func readPlainScreen() async throws -> String {
    guard let handle = directory.connect(endpoint, name: row.id, request: .screen) else { return "" }
    defer { try? handle.close() }
    var out = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    let deadline = ContinuousClock.now + .milliseconds(250)
    while ContinuousClock.now < deadline {
      let n = PlatformC.read(handle.fileDescriptor, &buf, buf.count)
      if n > 0 {
        out.append(buf, count: n)
        if out.count >= 64 * 1024 {
          break
        }
      } else if n == 0 {
        break
      } else if errno == EAGAIN || errno == EINTR {
        try? await Task.sleep(for: .milliseconds(5))
      } else {
        break
      }
    }
    return RostaText.stripANSI(out)
  }
}
