import Foundation

enum SupaCodeStart {
  /// CLI ids are percent-encoded directory paths with a trailing slash (`worktree list`).
  static func identifier(_ path: String) -> String {
    let directory = path.hasSuffix("/") ? path : path + "/"
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    return directory.addingPercentEncoding(withAllowedCharacters: allowed) ?? directory
  }
}
