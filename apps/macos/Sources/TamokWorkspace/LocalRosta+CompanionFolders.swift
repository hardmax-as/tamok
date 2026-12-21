import Darwin
import Foundation
import Synchronization

nonisolated extension LocalRosta {
  /// Tamok Workspace's bundle identifier. Its bundled host keeps rosta sessions in `<identifier>/Host/rosta`.
  static let workspaceIdentifier = "com.hardmax.tamok.workspace"

  /// The other rosta session folder on this Mac, by the host's rule (`RostaAutoDiscovery.companionRostaDirectories`):
  /// the bundled Workspace also watches the standalone CLI's `Tamok/rosta`, and a standalone setup watches the bundled
  /// host's `<identifier>/Host/rosta`. A bundle with another identifier (a fixture or contributor build) has no
  /// companion, as in the host. A custom data folder, an explicit keeper folder or a disposable workspace isolates
  /// Workspace, so it never sees the live user's folders.
  static func companionSessionsDirectories(hostConfigDirectory: URL, environment: [String: String]) -> [URL] {
    let isolating = [
      "TAMOK_DATA_DIR", "TAMOK_KEEPER_DIRECTORY", "TAMOK_KEEPER_ONLY_DIRECTORY", "TAMOK_DISPOSABLE_WORKSPACE",
    ]
    guard !isolating.contains(where: { environment[$0] != nil }) else { return [] }
    let support = hostConfigDirectory.deletingLastPathComponent()
    let companion: URL
    if hostConfigDirectory.lastPathComponent == "Host" {
      guard support.lastPathComponent == workspaceIdentifier else { return [] }
      companion = support.deletingLastPathComponent().appending(path: "Tamok/rosta", directoryHint: .isDirectory)
    } else {
      companion = support.appending(path: "\(workspaceIdentifier)/Host/rosta", directoryHint: .isDirectory)
    }
    let primary = resolveSessionsDirectory(hostConfigDirectory: hostConfigDirectory, environment: environment)
    let canonical = canonicalParentURL(for: companion)
    return canonical.path == primary.path ? [] : [canonical]
  }
}

extension RostaInstallation {
  /// Workspace's own session folder, then the companion one.
  var watchedDirectories: [URL] {
    [sessionsDirectory] + companionDirectories
  }

  /// The session folder that holds `shell`: the one discovery recorded, else Workspace's own.
  func directoryPath(of shell: LocalShell) -> String {
    shell.rostaDirectory ?? sessionsDirectory.path
  }

  /// This installation as it serves `shell`. An external session found in a companion folder attaches there; nil
  /// means this installation does not watch that folder, so an isolated environment never reaches a live one.
  func serving(_ shell: LocalShell) -> RostaInstallation? {
    let folder = directoryPath(of: shell)
    guard folder != sessionsDirectory.path else { return self }
    guard let companion = companionDirectories.first(where: { $0.path == folder }) else { return nil }
    return RostaInstallation(
      keeperExecutable: keeperExecutable, rostaExecutable: rostaExecutable, usesSubcommand: usesSubcommand,
      sessionsDirectory: companion
    )
  }
}

/// kqueue vnode sources on rosta session folders. A session folder added, removed or renamed wakes Workspace once; an
/// idle folder costs no wakeups and no timer runs.
/// - A folder that does not exist yet, such as the standalone CLI's before its first `rosta new`, is followed through
///   its nearest existing parent (at most three levels up, which reaches Application Support from either layout).
///   Other changes in that parent are ignored.
/// - A session folder a scan found before its keeper bound `keeper.v1` is watched too (`follow`), because binding the
///   socket raises no event on the folder above it.
final nonisolated class LocalRostaFolderWatch: Sendable {
  private struct Target: Equatable {
    let path: String
    /// The folder this target stands in for while it does not exist yet.
    let awaiting: URL?
  }

  private struct State {
    var sources: [DispatchSourceFileSystemObject] = []
    var sessionFolders: [String] = []
  }

  /// At most this many not-yet-live session folders are watched at once.
  static let sessionFolderLimit = 16
  private static let queue = DispatchQueue(label: "com.hardmax.tamok.rosta-folders", qos: .utility)
  private static let parentLevels = 3

  let folders: [URL]
  private let onChange: @Sendable () -> Void
  /// Nil once cancelled.
  private let state = Mutex<State?>(State())

  /// Arms before returning, so a scan that follows misses nothing that changes afterwards.
  init(folders: [URL], onChange: @escaping @Sendable () -> Void) {
    self.folders = folders
    self.onChange = onChange
    Self.queue.sync { arm() }
  }

  deinit {
    let armed = state.withLock { state in
      defer { state = nil }
      return state?.sources ?? []
    }
    armed.forEach { $0.cancel() }
  }

  /// Watches these session folders as well, replacing the last set, until a scan finds them live.
  func follow(sessionFolders: [String]) {
    let changed = state.withLock { state in
      guard let current = state?.sessionFolders, current != sessionFolders else { return false }
      state?.sessionFolders = sessionFolders
      return true
    }
    guard changed else { return }
    Self.queue.async { [weak self] in
      self?.arm()
      // The keeper may have bound its socket before the new source was armed.
      self?.onChange()
    }
  }

  /// Replaces every source, so a folder that appeared, moved or vanished is watched where it is now. A folder made
  /// between finding the targets and activating their sources raised no event, so the targets are checked again.
  private func arm() {
    for _ in 0 ... Self.parentLevels {
      let targets = currentTargets()
      let fresh = targets.compactMap(makeSource)
      let replaced: [DispatchSourceFileSystemObject]? = state.withLock { state in
        guard let current = state?.sources else { return nil }
        state?.sources = fresh
        return current
      }
      (replaced ?? fresh).forEach { $0.cancel() }
      fresh.forEach { $0.activate() }
      guard replaced != nil, currentTargets() != targets else { return }
    }
  }

  private func currentTargets() -> [Target] {
    let sessionFolders = state.withLock { $0?.sessionFolders ?? [] }
    return folders.compactMap(Self.target) + sessionFolders.compactMap { path in
      Self.target(for: URL(filePath: path, directoryHint: .isDirectory), parentLevels: 0)
    }
  }

  /// The folder, or its nearest existing parent within `parentLevels`.
  private static func target(for folder: URL) -> Target? {
    target(for: folder, parentLevels: parentLevels)
  }

  private static func target(for folder: URL, parentLevels: Int) -> Target? {
    var candidate = folder
    for level in 0 ... parentLevels {
      var info = stat()
      if stat(candidate.path, &info) == 0 {
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return Target(path: candidate.path, awaiting: level == 0 ? nil : folder)
      }
      guard errno == ENOENT else { return nil }
      candidate = candidate.deletingLastPathComponent()
    }
    return nil
  }

  private func makeSource(for target: Target) -> DispatchSourceFileSystemObject? {
    let fd = open(target.path, O_EVTONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .link, .delete, .rename, .revoke], queue: Self.queue
    )
    source.setEventHandler { [weak self, weak source] in
      guard let self, let source else { return }
      if let awaited = target.awaiting {
        // A parent folder is shared with other apps: only the awaited folder appearing matters.
        guard Self.target(for: awaited) != target else { return }
        arm()
      } else if !source.data.isDisjoint(with: [.delete, .rename, .revoke]) {
        arm()
      }
      onChange()
    }
    source.setCancelHandler { close(fd) }
    return source
  }
}

/// Workspace's state for following rosta session folders.
final class LocalRostaState {
  var watch: LocalRostaFolderWatch?
  var sync: Task<Void, Never>?
  /// A folder changed since the last scan began.
  var changed = false

  /// The pause before a scan after a change, which also gathers a burst of changes into one scan.
  static let debounce: Duration = .milliseconds(150)
}

extension LocalWorkspace {
  /// Watches both rosta session folders, so sessions started outside Workspace appear without a manual Refresh.
  func watchRostaFolders() {
    let folders = rosta?.watchedDirectories ?? []
    guard folders != rostaState.watch?.folders ?? [] else { return }
    rostaState.watch = folders.isEmpty ? nil : LocalRostaFolderWatch(folders: folders) { [weak self] in
      Task { @MainActor in
        self?.rostaState.changed = true
        self?.followRostaFolders()
      }
    }
  }

  /// One scan at a time, `debounce` after a change, then again while changes keep coming. Nothing runs on a quiet Mac.
  private func followRostaFolders() {
    guard rostaState.sync == nil else { return }
    rostaState.sync = Task { [weak self] in
      while let self, rostaState.changed, !Task.isCancelled {
        try? await Task.sleep(for: LocalRostaState.debounce)
        rostaState.changed = false
        await syncExternalRostaSessions(expectedRevision: revision)
      }
      self?.rostaState.sync = nil
    }
  }

  /// Explains a viewer whose `rosta attach` fallback ended after the keeper refused Workspace's direct attach while
  /// the keeper still runs, so it turned this peer away rather than going away itself.
  func rostaRefusalMessage(for shell: LocalShell, view: LocalTerminal) -> String? {
    guard view.directAttachRefused, let rosta = rosta?.serving(shell), let identity = shell.socket,
          LocalRosta.isLive(socket: rosta.socketPath(for: shell.name), expectedIdentity: identity)
    else { return nil }
    return "rosta refused to attach this session to Tamok Workspace. Update rosta, or attach to it in a terminal "
      + "with rosta attach \(shell.name)."
  }
}
