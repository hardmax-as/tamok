#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Open the policy's canonical path once, refusing symlinks in every component. The thumbnail, magic-byte
/// check and file chunk use that descriptor even if a directory entry changes.
struct PreviewFile {
  let handle: FileHandle
  let size: Int
  let type: FileSniffer.Result

  init(path: String, requiresOwnedFile: Bool) throws {
    let name = (path as NSString).lastPathComponent
    let parent = (path as NSString).deletingLastPathComponent
    let directory = PlatformFile.openNoFollowAny(parent, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard directory >= 0 else { throw Self.openError(errno) }
    defer { close(directory) }
    let fd = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard fd >= 0 else { throw Self.openError(errno) }
    handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw WireError(preview: .notRegular) }
    guard !requiresOwnedFile || info.st_uid == getuid() else { throw WireError(preview: .outsideFolders) }
    size = Int(info.st_size)
    if requiresOwnedFile, size > WireLimits.maxAttachmentBytes {
      throw WireError(preview: .tooLarge)
    }
    let head = try handle.read(upToCount: FileSniffer.headBytes) ?? Data()
    type = FileSniffer.sniff(head, name: name)
    guard type.kind != .unknown else { throw WireError(preview: .fileType) }
  }

  static func openError(_ error: Int32) -> WireError {
    switch error {
    case ENOENT: WireError(preview: .notFound)
    case ELOOP, ENOTDIR: WireError(preview: .outsideFolders)
    default: WireError(preview: .unreadable)
    }
  }
}
