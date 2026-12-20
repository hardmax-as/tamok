#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// The Send tap copies an uploaded file into the checkout and session folder selected in the composer.
extension AttachmentService {
  /// The folder the composer proposes, relative to the session's folder.
  static let repositoryFolder = "attachments"

  func copyIntoRepository(
    storedName: String, relativePath: String, target: RepositoryAttachmentTarget, session: SessionSummary,
    earlier: AttachmentStore.StoredFile? = nil
  ) async throws -> AttachmentStore.StoredFile {
    guard !session.isStoredPiHistory, let cwd = session.cwd, cwd.hasPrefix("/") else { throw SourceError.notSupported }
    guard cwd == target.folder else {
      throw Self.refusal("This session is in another folder now. Choose Save in the repository again.")
    }
    let parts = relativePath.split(separator: "/").map(String.init)
    guard !storedName.isEmpty, !storedName.contains("/"), !storedName.hasPrefix("."), ChangesPath.isSafe(relativePath),
          // No hidden names: never into .git, .github or a dotfile.
          !parts.contains(where: { $0.hasPrefix(".") })
    else { throw Self.refusal("Choose a file name inside the session's folder.") }
    let root = try await repositoryRoot(of: cwd)
    let source = open(
      store.folder(for: session.id).appendingPathComponent(storedName).path,
      O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
    )
    guard source >= 0 else { throw Self.refusal("That attachment is no longer on the Mac. Attach it again.") }
    defer { close(source) }
    var upload = stat()
    guard fstat(source, &upload) == 0, upload.st_mode & S_IFMT == S_IFREG else {
      throw Self.refusal("The uploaded attachment is no longer a regular file.")
    }
    let parent = try RepositoryAttachmentFolder.openParent(for: parts.dropLast(), target: target, root: root)
    defer { close(parent) }
    let name = parts[parts.count - 1]
    if let earlier, let verified = try Self.retry(earlier, source: source, parent: parent, name: name) {
      return verified
    }
    let output = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
    guard output >= 0 else {
      let exists = errno == EEXIST
      throw Self.refusal(exists ? "\(relativePath) already exists. Choose another name." : "It could not be written.")
    }
    defer { close(output) }
    var head = [UInt8](repeating: 0, count: 512)
    let headCount = max(0, pread(source, &head, head.count, 0))
    let saved: (byteCount: Int, digest: Data)
    do {
      saved = try Self.contents(of: source, copyingTo: output)
      if let expected = earlier?.repositoryDigest,
         saved.digest != expected
      {
        throw Self.refusal("The uploaded attachment has changed.")
      }
    } catch {
      unlinkat(parent, name, 0)
      throw Self.refusal("It could not be written.")
    }
    let sniffed = FileSniffer.sniff(Data(head.prefix(headCount)), name: name)
    return AttachmentStore.StoredFile(
      name: name, path: cwd + "/" + relativePath, byteCount: saved.byteCount, kind: sniffed.kind,
      contentType: sniffed.contentType, repositoryDigest: saved.digest
    )
  }

  private static func retry(
    _ earlier: AttachmentStore.StoredFile, source: Int32, parent: Int32, name: String
  ) throws -> AttachmentStore.StoredFile? {
    let changed = refusal("The attachment has changed since the first save. Choose a new name.")
    guard let digest = earlier.repositoryDigest else { throw changed }
    let existing = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard existing >= 0 else {
      guard errno == ENOENT else { throw changed }
      return nil
    }
    defer { close(existing) }
    var opened = stat(), current = stat()
    guard fstat(existing, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG, opened.st_size == earlier.byteCount,
          try contents(of: source).digest == digest, try contents(of: existing).digest == digest,
          fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
          current.st_dev == opened.st_dev, current.st_ino == opened.st_ino, current.st_size == opened.st_size,
          PlatformStat.changedTimestamp(current) == PlatformStat.changedTimestamp(opened) else { throw changed }
    return earlier
  }

  /// The git work tree holding `cwd`, by git now. `cwd` must lie inside it by its own spelling (it has no symbolic
  /// links, which the directory walk enforces), with no hidden folder between, and the work tree must not be the home
  /// folder or hold it.
  private func repositoryRoot(of cwd: String) async throws -> String {
    let found = await GitCommand.worktreeRoot(
      cwd: cwd, runner: changes.runner, git: changes.git, environment: changes.gitEnvironment
    )
    guard let root = found else { throw Self.refusal("The session's folder is not in a git repository.") }
    guard cwd == root || cwd.hasPrefix(root + "/") else {
      throw Self.refusal("The session's folder is reached through a symbolic link. Save it on the Mac instead.")
    }
    let home = policy.home
    guard root != "/", root != home, !home.hasPrefix(root + "/") else {
      throw Self.refusal("The session's repository is your home folder. Save it on the Mac instead.")
    }
    let inside = cwd.dropFirst(root.count).split(separator: "/").map(String.init)
    guard !inside.contains(where: { $0.hasPrefix(".") }) else {
      throw Self.refusal("The session's folder is inside a hidden folder. Save it on the Mac instead.")
    }
    return root
  }

  private static func contents(
    of source: Int32, copyingTo output: Int32? = nil
  ) throws -> (byteCount: Int, digest: Data) {
    let input = FileHandle(fileDescriptor: source, closeOnDealloc: false)
    let destination = output.map { FileHandle(fileDescriptor: $0, closeOnDealloc: false) }
    var hash = SHA256()
    var total = 0
    while let bytes = try input.read(upToCount: 64 * 1024), !bytes.isEmpty {
      total += bytes.count
      guard total <= WireLimits.maxAttachmentBytes else { throw refusal("The attachment is too large.") }
      try destination?.write(contentsOf: bytes)
      hash.update(data: bytes)
    }
    return (total, Data(hash.finalize()))
  }

  static func refusal(_ message: String) -> WireError {
    WireError(code: .refused, message: message)
  }
}
