import Foundation
import TamokProtocol

extension ClaudeParsers {
  struct Results {
    var calls = Set<String>()
    var completed: [String: ToolResult] = [:]
  }

  static func toolResults(_ lines: [[String: Any]], includeSidechain: Bool) -> Results {
    var results = Results()
    for line in lines where line["isMeta"] as? Bool != true {
      guard includeSidechain || line["isSidechain"] as? Bool != true,
            let message = line["message"] as? [String: Any], let blocks = message["content"] as? [[String: Any]]
      else { continue }
      if line["type"] as? String == "assistant" {
        for block in blocks where block["type"] as? String == "tool_use" {
          if let id = block["id"] as? String {
            results.calls.insert(id)
          }
        }
      }
      guard line["type"] as? String == "user" else { continue }
      for block in blocks where block["type"] as? String == "tool_result" {
        guard let id = block["tool_use_id"] as? String else { continue }
        let images = (block["content"] as? [[String: Any]] ?? []).lazy
          .filter { $0["type"] as? String == "image" }
          .compactMap { $0["source"] as? [String: Any] }.prefix(4).compactMap(TranscriptImages.capture)
        results.completed[id] = ToolResult(
          failed: block["is_error"] as? Bool ?? false,
          endedAt: ISODate.parse(line["timestamp"]),
          output: plainText(block["content"]),
          imageIDs: Array(images)
        )
      }
    }
    return results
  }
}

extension CodexParsers {
  static func toolResult(_ payload: [String: Any], timestamp: Date?) -> ToolResult {
    let text = messageText(payload["output"])
    // exec_command puts its exit status in the header, before the command's own output.
    let header = text?.prefix(512).components(separatedBy: "\nOutput:").first ?? ""
    var exitCode = header.firstMatch(of: /(?:^|\n)Process exited with code (-?\d+)(?:\n|$)/).flatMap { Int($0.1) }
    var output = text
    if let text, text.hasPrefix("{"), let object = JSONLines.object(Data(text.utf8)),
       let metadata = object["metadata"] as? [String: Any]
    {
      exitCode = metadata["exit_code"] as? Int
      output = object["output"] as? String
    }
    let failed = payload["status"] as? String == "failed" ? true : exitCode.map { $0 != 0 }
    return ToolResult(failed: failed, endedAt: timestamp, output: output)
  }
}

extension CodexParsers {
  /// Header lines in the patch grammar. Context and new file contents carry a leading space, - or +.
  static func patchTargets(_ payload: [String: Any]) -> [String]? {
    guard let name = payload["name"] as? String,
          ["apply_patch", "functions.apply_patch"].contains(name) else { return nil }
    let arguments = (payload["arguments"] as? String).flatMap { JSONLines.object(Data($0.utf8)) }
    guard let patch = payload["input"] as? String ?? arguments?["patch"] as? String ?? arguments?["input"] as? String,
          patch.hasPrefix("*** Begin Patch\n") else { return nil }
    let prefixes = ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "]
    var paths: [String] = []
    for line in patch.split(separator: "\n") {
      if line == "*** End Patch" {
        break
      }
      guard let prefix = prefixes.first(where: { line.hasPrefix($0) }) else { continue }
      let path = String(line.dropFirst(prefix.count))
      if !path.isEmpty, path.utf8.count <= WireLimits.maxPathCharacters, !paths.contains(path) {
        paths.append(path)
      }
      if paths.count == 32 {
        break
      }
    }
    return paths.isEmpty ? nil : paths
  }
}
