#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

struct RepositoryAttachmentFolder {
  let fd: Int32
  let root: String
  let target: RepositoryAttachmentTarget

  /// The caller owns the returned cwd descriptor and uses it for the copy. Find the nearest .git marker
  /// during the same no-follow walk, including the marker file of a linked worktree.
  static func open(_ path: String) throws -> Self {
    var current = PlatformC.open("/", O_RDONLY | O_DIRECTORY)
    guard current >= 0 else { throw AttachmentService.refusal("The session's folder is gone.") }
    do {
      var reached = ""
      var root = ""
      var checkout = ""
      for part in path.split(separator: "/").map(String.init) {
        guard part != ".", part != ".." else { throw AttachmentService.refusal("Choose a plain folder.") }
        let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard next >= 0
        else { throw AttachmentService.refusal("The session's folder is gone or reached through a link.") }
        close(current)
        current = next
        reached += "/" + part
        var marker = stat()
        if fstatat(current, ".git", &marker, AT_SYMLINK_NOFOLLOW) == 0 {
          guard [S_IFDIR, S_IFREG].contains(marker.st_mode & S_IFMT) else {
            throw AttachmentService.refusal("The repository marker is not a file or directory.")
          }
          root = reached
          checkout = try checkoutIdentity(in: current, marker: marker)
        }
      }
      guard !root.isEmpty else { throw AttachmentService.refusal("The session's folder is not in a git repository.") }
      var subfolder = stat()
      let hasFolder = fstatat(current, AttachmentService.repositoryFolder, &subfolder, AT_SYMLINK_NOFOLLOW) == 0
      let target = try RepositoryAttachmentTarget(
        folder: path, identity: checkout + "/" + identity(current),
        attachmentsDirectory: hasFolder ? "\(subfolder.st_dev):\(subfolder.st_ino)" : nil
      )
      return Self(fd: current, root: root, target: target)
    } catch {
      close(current)
      throw error
    }
  }

  private static func checkoutIdentity(in folder: Int32, marker: stat) throws -> String {
    let checkout = try identity(folder) + "/\(marker.st_dev):\(marker.st_ino)"
    guard marker.st_mode & S_IFMT == S_IFREG else { return checkout }
    let refusal = AttachmentService.refusal("The linked checkout's Git directory could not be verified.")
    let fd = openat(folder, ".git", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw refusal }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    let limit = Int(PATH_MAX) + 10
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_dev == marker.st_dev, info.st_ino == marker.st_ino, info.st_size < limit,
          let bytes = try file.read(upToCount: limit), bytes.count == info.st_size,
          let line = String(data: bytes, encoding: .utf8), line.hasPrefix("gitdir: ")
    else { throw refusal }
    var path = line.dropFirst("gitdir: ".count)
    while path.utf8.last == 10 || path.utf8.last == 13 {
      path = path.dropLast()
    }
    guard !path.isEmpty, !path.utf8.contains(0) else { throw refusal }
    // Git resolves a relative gitfile entry from the worktree containing it.
    let git = PlatformFile.openNoFollowAny(String(path), at: folder, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard git >= 0 else { throw refusal }
    defer { close(git) }
    return try checkout + "/" + identity(git)
  }

  /// Returns the verified parent descriptor for exclusive creation, or closes it on refusal.
  static func openParent(
    for parts: ArraySlice<String>,
    target: RepositoryAttachmentTarget,
    root: String
  ) throws -> Int32 {
    let opened = try open(target.folder)
    var parent = opened.fd
    do {
      guard opened.root == root, opened.target.identity == target.identity else {
        throw AttachmentService.refusal("The repository or session folder has changed. Choose the destination again.")
      }
      if let chosen = target.attachmentsDirectory, chosen != opened.target.attachmentsDirectory {
        throw AttachmentService.refusal("The attachments folder has changed. Choose the destination again.")
      }
      for (index, part) in parts.enumerated() {
        let expectedDirectory = index == 0 && part == AttachmentService.repositoryFolder ? target
          .attachmentsDirectory : nil
        if expectedDirectory == nil, mkdirat(parent, part, 0o755) != 0, errno != EEXIST {
          throw AttachmentService.refusal("The folder \(part) could not be made.")
        }
        let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard next >= 0 else { throw AttachmentService.refusal("\(part) is not a folder in the session's folder.") }
        close(parent)
        parent = next
        if let chosen = expectedDirectory,
           try RepositoryAttachmentFolder.identity(parent) != chosen
        {
          throw AttachmentService.refusal("The attachments folder has changed. Choose the destination again.")
        }
      }
      return parent
    } catch {
      close(parent)
      throw error
    }
  }

  static func identity(_ fd: Int32) throws -> String {
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw AttachmentService.refusal("The session's folder is gone.") }
    return "\(info.st_dev):\(info.st_ino)"
  }
}
