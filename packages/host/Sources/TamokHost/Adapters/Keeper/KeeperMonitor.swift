#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// One serial poll loop per source; no per-row tasks. A disconnect, invalid frame or timeout drops
/// the whole watch. The next directory pass requests a fresh snapshot, at most once per second.
struct KeeperMonitor {
  let directory: KeeperDirectory
  let keyboard: Bool
  let managedSize: Bool
  let managedSend: Bool
  let rawKeys: Bool
  var watches: [String: Watch] = [:]
  private var expected: Set<String>?
  var inventoryComplete: Bool {
    expected == Set(watches.compactMap { $0.value.row == nil ? nil : $0.key })
  }

  var nextScan = ContinuousClock.now

  init(
    directory: KeeperDirectory,
    managedSend: Bool = false,
    managedSize: Bool = false,
    keyboard: Bool = false,
    rawKeys: Bool = false
  ) {
    self.keyboard = keyboard
    self.managedSize = managedSize
    self.managedSend = managedSend
    self.rawKeys = rawKeys
    self.directory = directory
  }

  struct Watch {
    let endpoint: KeeperDirectory.Endpoint
    let handle: FileHandle
    let mode: KeeperDirectory.WatchMode
    let instance = UUID()
    let requestedSize: Bool
    let requestedManaged: Bool
    let requestedRawKeys: Bool
    var supportsKeyboard = false
    var supportsNotices = false
    var capabilities: SessionCapabilities = []
    var row: SessionSummary?
    var broadcastStatus: BroadcastStatus?
    var pending: [UInt8] = []
    var deadline: ContinuousClock.Instant? = .now + .seconds(2)
    var remainingBytes = 64 * 1024

    mutating func read(id: String) throws {
      var buffer = [UInt8](repeating: 0, count: 4096)
      let count = PlatformC.read(handle.fileDescriptor, &buffer, buffer.count)
      if count < 0, [EAGAIN, EINTR].contains(errno) {
        return
      }
      guard count > 0, count <= remainingBytes else { throw KeeperRow.Invalid.row }
      remainingBytes -= count
      for byte in buffer.prefix(count) {
        if byte == 10 {
          if row == nil, capabilities.isEmpty, readCapabilities() {
            pending.removeAll(keepingCapacity: true)
            continue // Keep the original deadline until the first status row.
          }
          let update = try KeeperRow(bytes: pending)
          let now = Date()
          // The initial watch snapshot can describe a report from before the host started.
          broadcastStatus = row != nil && update.report?.state == .idle
            ? BroadcastStatus(at: now, app: update.report?.app) : nil
          var next = update.session(id: id, previous: row, now: now)
          next.capabilities = capabilities
          if endpoint.hasHistory, capabilities.contains(.readScreen) {
            next.capabilities.insert(.readTerminalHistory)
          }
          next.terminalInstance = supportsKeyboard ? instance : nil
          row = next
          pending.removeAll(keepingCapacity: true)
          deadline = nil
        } else {
          guard pending.count < KeeperRow.maxBytes - 1 else { throw KeeperRow.Invalid.row }
          if deadline == nil {
            deadline = .now + .seconds(2)
          }
          pending.append(byte)
        }
      }
    }

    mutating func readCapabilities() -> Bool {
      func line(_ text: String) -> Bool {
        pending.elementsEqual(text.utf8)
      }
      // Only W 1 4 can return the notify names, and it returns no other managed names.
      let notify = mode == .keyboardNotify
      let keyboard = mode == .keyboard || notify
      let keysWithSize = keyboard && line(notify ? "managed-keys-size-notify-v1" : "managed-keys-size-v1")
      let keys = keysWithSize || (keyboard && line(notify ? "managed-keys-notify-v1" : "managed-keys-v1"))
      let size = keysWithSize || (mode == .size && line("managed-size-v1"))
      let send = keys || size || (mode == .managed && line("managed-send-v1"))
      let screenNotices = notify && line("screen-notify-v1")
      guard send || screenNotices || line("screen-v1") else { return false }
      let trusted = send && endpoint.ownsPeerDirectory(handle)
      supportsKeyboard = keys && trusted
      supportsNotices = notify && (keys || screenNotices)
      capabilities = [.readScreen]
      // Keys, paste and Stop from a client go through this keyboard grant (TAM-144); the host checks the device and
      // the shell instance on each write.
      if supportsKeyboard {
        capabilities.insert(.sendKeys)
      }
      if requestedSize, size, trusted {
        capabilities.insert(.resize)
      }
      if requestedManaged, trusted {
        capabilities.insert(.sendText)
        capabilities.insert(.closeSession)
      }
      if requestedRawKeys, trusted {
        capabilities.insert(.sendKeys)
      }
      return true
    }
  }

  /// Each listed session's keeper process, whose child shell tree is the session (TAM-137).
  func processRoots() -> [String: [Int32]] {
    watches.compactMapValues { watch in
      watch.row == nil ? nil : KeeperDirectory.peerPID(watch.handle).map { [$0] }
    }
  }

  func broadcastStatus(_ id: String) -> BroadcastStatus? {
    watches[id]?.broadcastStatus
  }

  func screenEndpoint(for id: String) -> KeeperDirectory.Endpoint? {
    guard let watch = watches[id], watch.row?.capabilities.contains(.readScreen) == true else { return nil }
    return watch.endpoint
  }

  func controlTarget(
    for id: String,
    needs capability: SessionCapabilities = .sendText
  ) -> (KeeperDirectory.Endpoint, Data)? {
    guard let watch = watches[id], watch.row?.capabilities.contains(capability) == true,
          let peer = KeeperDirectory.peerToken(watch.handle) else { return nil }
    return (watch.endpoint, peer)
  }

  struct KeyboardTarget {
    let endpoint: KeeperDirectory.Endpoint
    let peer: Data
    /// The keeper offers a J 0 1 grant with change notices.
    let notify: Bool
  }

  func keyboardTarget(for id: String, instance: UUID) -> KeyboardTarget? {
    guard let watch = watches[id], watch.row?.terminalInstance == instance,
          let (endpoint, peer) = controlTarget(for: id, needs: .readScreen) else { return nil }
    return KeyboardTarget(endpoint: endpoint, peer: peer, notify: watch.supportsNotices)
  }

  /// A keeper that offers an S 0 1 change watch for this session's screen.
  func changeEndpoint(for id: String) -> KeeperDirectory.Endpoint? {
    guard let watch = watches[id], watch.supportsNotices else { return nil }
    return screenEndpoint(for: id)
  }

  func watch(_ endpoint: KeeperDirectory.Endpoint, id: String, mode: KeeperDirectory.WatchMode) -> Watch? {
    directory.connect(endpoint, name: id, request: .extendedWatch(mode)).map {
      Watch(
        endpoint: endpoint, handle: $0, mode: mode,
        requestedSize: managedSize, requestedManaged: managedSend, requestedRawKeys: rawKeys
      )
    }
  }

  var legacyMode: KeeperDirectory.WatchMode {
    managedSize ? .size : (managedSend ? .managed : .preview)
  }

  mutating func scan() {
    let scanned = directory.scanBounded()
    let endpoints = scanned?.endpoints ?? [:]
    expected = scanned?.complete == true ? Set(endpoints.keys) : nil
    watches = watches.filter { endpoints[$0.key] == $0.value.endpoint }
    for (id, endpoint) in endpoints {
      if watches[id] != nil {
        watches[id]?.remainingBytes = 64 * 1024
      } else {
        watches[id] = watch(endpoint, id: id, mode: keyboard ? .keyboardNotify : legacyMode)
      }
    }
    nextScan = .now + .seconds(1)
  }

  mutating func pollSessions() -> [SessionSummary] {
    let batch = preparePoll()
    var fds = batch.fds
    withExtendedLifetime(batch.handles) {
      _ = poll(&fds, nfds_t(fds.count), 250)
    }
    return finishPoll(batch, ready: fds)
  }
}
