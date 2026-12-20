import AppKit
import CoreServices
import Foundation

/// Waits while no Workspace window is on screen. The application counts as visible when any part
/// of one of its windows can be seen. Minimized, hidden and fully covered windows do not count, and
/// neither do windows on another Space. Showing one again ends the wait at once.
enum ScreenPresence {
  static func untilVisible() async {
    guard NSApp?.occlusionState.contains(.visible) == false else { return }
    let changes = NotificationCenter.default
      .notifications(named: NSApplication.didChangeOcclusionStateNotification)
      .map { _ in () }
    for await _ in changes where NSApp?.occlusionState.contains(.visible) != false {
      return
    }
  }
}

/// Where each checkout's files and private Git directory live. A linked worktree keeps its index
/// and HEAD under the main checkout's `.git/worktrees/<name>`; its refs live in the shared directory.
nonisolated struct CheckoutLayout: Equatable, Sendable {
  /// A watched folder, with a trailing slash, and the checkout it belongs to.
  let owners: [(prefix: String, checkout: String)]
  /// Each shared Git directory, with a trailing slash, and every checkout that uses it.
  let shared: [(prefix: String, checkouts: Set<String>)]

  init(_ checkouts: [String], gitDirectory: (String) -> String? = Self.gitDirectory) {
    var owners: [(String, String)] = []
    var shared: [String: Set<String>] = [:]
    for checkout in checkouts {
      owners.append((Self.folder(checkout), checkout))
      let git = gitDirectory(checkout) ?? checkout + "/.git"
      let parent = URL(filePath: git).deletingLastPathComponent()
      // A linked worktree's Git directory is <shared>/worktrees/<name>.
      let common = parent.lastPathComponent == "worktrees" ? parent.deletingLastPathComponent().path : git
      if common != git {
        owners.append((Self.folder(git), checkout))
      }
      shared[Self.folder(common), default: []].insert(checkout)
    }
    // The longest prefix decides, so a linked worktree's Git directory wins over the main checkout.
    self.owners = owners.sorted { $0.0.count > $1.0.count }
    self.shared = shared.map { ($0.key, $0.value) }.sorted { $0.0 < $1.0 }
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.owners.elementsEqual(rhs.owners) { $0 == $1 } && lhs.shared.elementsEqual(rhs.shared) { $0 == $1 }
  }

  var watchedFolders: [String] {
    Array(Set(owners.map { String($0.prefix.dropLast()) })).sorted()
  }

  /// The checkouts whose counts a change in `folder` can affect. Object and log writes change no
  /// counts. A branch moving in the shared refs can change the counts of every checkout using them.
  func checkouts(touchedBy folder: String) -> Set<String> {
    let path = Self.folder(folder)
    if path.contains("/.git/objects/") || path.contains("/.git/logs/") {
      return []
    }
    if let refs = shared.first(where: { path.hasPrefix($0.prefix + "refs/") }) {
      return refs.checkouts
    }
    return owners.first { path.hasPrefix($0.prefix) }.map { [$0.checkout] } ?? []
  }

  private static func folder(_ path: String) -> String {
    path.hasSuffix("/") ? path : path + "/"
  }

  /// A linked worktree's `.git` is a file naming its Git directory. Only that one line is read.
  static func gitDirectory(_ checkout: String) -> String? {
    guard let handle = FileHandle(forReadingAtPath: checkout + "/.git"),
          let data = try? handle.read(upToCount: 4096) else { return nil }
    try? handle.close()
    guard let text = String(bytes: data, encoding: .utf8), text.hasPrefix("gitdir: ") else { return nil }
    let path = text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
    return path.hasPrefix("/") ? LocalRepositories.resolvedPath(path) : nil
  }
}

/// What the uncommitted-count refresh waits for and remembers between runs.
final class CheckoutRefresh {
  let watcher = CheckoutChangeWatcher()
  /// Tests replace the wait for an on-screen window.
  var untilVisible: () async -> Void = { await ScreenPresence.untilVisible() }

  /// Reads each checkout's line counts, at most four git processes at a time.
  @concurrent static func read(
    _ paths: [String], read: @escaping @Sendable (String) async -> LineChanges?
  ) async -> [String: LineChanges] {
    await withTaskGroup(of: (String, LineChanges?).self) { group in
      var pending = paths.makeIterator()
      for _ in 0 ..< 4 {
        if let path = pending.next() {
          group.addTask { await (path, read(path)) }
        }
      }
      var result: [String: LineChanges] = [:]
      while let (path, value) = await group.next() {
        result[path] = value
        if let path = pending.next() {
          group.addTask { await (path, read(path)) }
        }
      }
      return result
    }
  }
}

/// Tracks which checkouts had file events since their counts were last read, through one
/// FSEvents stream over all listed checkouts. Without a stream every checkout counts as changed.
final class CheckoutChangeWatcher {
  private var stream: FSEventStreamRef?
  private var layout: CheckoutLayout?
  private var events: [String: Int] = [:]
  private var reads: [String: Int] = [:]
  private var sequence = 0

  /// Starts a stream for a new set of checkouts. Every checkout starts unread.
  func watch(_ checkouts: [String]) {
    let next = CheckoutLayout(checkouts)
    guard next != layout else { return }
    stop()
    layout = next
    events = [:]
    reads = [:]
    start(next.watchedFolders)
  }

  /// The checkouts to read now, and the sequence to record once they are read. Events that arrive
  /// while they are read keep them stale for the next refresh.
  func stale(in checkouts: [String]) -> (paths: [String], sequence: Int) {
    guard stream != nil else { return (checkouts, sequence) }
    let stale = checkouts.filter { checkout in reads[checkout].map { events[checkout, default: 0] > $0 } ?? true }
    return (stale, sequence)
  }

  func markRead(_ checkouts: [String], at sequence: Int) {
    for checkout in checkouts {
      reads[checkout] = sequence
    }
  }

  func stop() {
    guard let stream else { return }
    FSEventStreamStop(stream)
    FSEventStreamInvalidate(stream)
    FSEventStreamRelease(stream)
    self.stream = nil
    Unmanaged.passUnretained(self).release()
  }

  /// Dropped or coalesced events mark every checkout, since their paths are unknown.
  fileprivate func record(_ folders: [String], flags: [FSEventStreamEventFlags]) {
    guard let layout else { return }
    sequence += 1
    let lost = FSEventStreamEventFlags(
      kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagUnmount
    )
    for (folder, flag) in zip(folders, flags) {
      let touched = flag & lost != 0 ? Set(layout.owners.map(\.checkout)) : layout.checkouts(touchedBy: folder)
      for checkout in touched {
        events[checkout] = sequence
      }
    }
  }

  private func start(_ folders: [String]) {
    guard !folders.isEmpty else { return }
    // The stream holds a reference until `stop`, so a callback never outlives the watcher.
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passRetained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil
    )
    let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
    guard let stream = FSEventStreamCreate(
      kCFAllocatorDefault, checkoutEvents, &context, folders as CFArray,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags
    ) else {
      Unmanaged.passUnretained(self).release()
      return
    }
    FSEventStreamSetDispatchQueue(stream, .main)
    guard FSEventStreamStart(stream) else {
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
      Unmanaged.passUnretained(self).release()
      return
    }
    self.stream = stream
  }
}

/// Runs on the main queue, as set by `FSEventStreamSetDispatchQueue`.
private let checkoutEvents: FSEventStreamCallback = { _, info, count, paths, flags, _ in
  guard let info, let folders = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
  let eventFlags = Array(UnsafeBufferPointer(start: flags, count: count))
  let watcher = Unmanaged<CheckoutChangeWatcher>.fromOpaque(info).takeUnretainedValue()
  MainActor.assumeIsolated {
    watcher.record(folders, flags: eventFlags)
  }
}
