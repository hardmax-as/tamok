import Foundation
import TamokProtocol

/// A page is one complete plain-text window from one named session. A redraw can change the
/// comparison screen, so its bytes are never spliced into the page.
struct ZmxHistory {
  let binary: String
  let runner: any CommandRunner
  var environment: [String: String] = [:]

  func read(_ name: String, size: ZmxScreenSize?) async throws -> TerminalHistory? {
    guard ZmxParsers.isAddressable(name) else { throw SourceError.notSupported }
    // The VT mode prologue may set several modes before DECSET 1049. Reading its bounded
    // prefix also works when the alternate grid itself exceeds the page size limit.
    let mode = try await run(name, ["--vt", "--screen"], limit: 1024)
    let alternate = lossyUTF8(mode.stdout).matches(of: /\u{1B}\[\?([0-9;]+)h/).contains {
      $0.1.split(separator: ";").contains("1049")
    }
    guard !alternate else { return nil }

    let page: TerminalHistory
    do {
      page = try await window(name, rows: TerminalHistory.scrollbackRows, columns: size?.columns)
    } catch let error as WireError where error.code == .tooLarge {
      page = try await window(name, rows: 16, columns: size?.columns)
    }
    guard !page.text.isEmpty else { return nil }
    if let size, page.text.utf8.lazy.filter({ $0 == 10 }).prefix(size.rows).count == size.rows {
      return page
    }
    // A partly cleared main grid can have retained rows even in a short window. An identical
    // capture proves there is nothing earlier. On a redraw, keep the actual window we captured.
    let screen = try await run(name, ["--screen"], limit: TerminalHistory.maxBytes)
    return !screen.truncated && page.text.utf8.elementsEqual(screen.stdout) ? nil : page
  }

  /// The CLI addresses captures by name. Recheck the owning process after reading the page.
  func confirmIdentity(of entry: ZmxSessionEntry) async throws {
    let list = try await runner.run(CommandRequest(
      binary, ["ls"], timeout: .seconds(2), maxOutputBytes: 1024 * 1024, environment: environment
    ))
    guard list.status == 0, !list.truncated, ZmxParsers.list(list.stdoutString).contains(where: {
      $0.name == entry.name && $0.pid == entry.pid && $0.created == entry.created
    }) else { throw SourceError.stalePrompt }
  }

  private func window(_ name: String, rows: Int, columns: Int?) async throws -> TerminalHistory {
    let result = try await run(name, ["--scrollback", String(rows)], limit: TerminalHistory.maxBytes)
    guard !result.truncated else { throw tooLarge }
    guard let text = String(data: result.stdout, encoding: .utf8) else {
      throw SourceError.commandFailed("Incomplete terminal text")
    }
    let page = TerminalHistory(text: text, columns: columns)
    guard page.isBounded else { throw tooLarge }
    return page
  }

  private var tooLarge: WireError {
    WireError(code: .tooLarge, message: "The terminal capture exceeds the history limit.")
  }

  private func run(_ name: String, _ options: [String], limit: Int) async throws -> CommandResult {
    let result = try await runner.run(CommandRequest(
      binary, ["history", name] + options, timeout: .seconds(2), maxOutputBytes: limit, environment: environment
    ))
    guard result.status == 0 else { throw SourceError.commandFailed("Could not read terminal history") }
    return result
  }
}
