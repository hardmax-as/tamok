/// Additional detail on a readFile refusal. Older clients still understand the enclosing wire error.
public enum FilePreviewRefusal: String, Codable, Sendable {
  case outsideFolders, notFound, sensitive, notRegular, invalidPath, fileType, tooLarge, unreadable

  public var message: String {
    switch self {
    case .outsideFolders: "Outside this session's folders"
    case .notFound: "File not found"
    case .sensitive: "This file is protected"
    case .notRegular: "Not a regular file"
    case .invalidPath: "Invalid file path"
    case .fileType: "This file type cannot be previewed"
    case .tooLarge: "Too large"
    case .unreadable: "The file could not be read"
    }
  }
}

public extension WireError {
  init(preview reason: FilePreviewRefusal) {
    self.init(code: reason == .tooLarge ? .tooLarge : .refused, message: reason.message)
    previewRefusal = reason
  }
}
