#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
#if canImport(Security)
  import Security
#endif

/// A separate nonblocking descriptor leaves the invoking shell's open-file flags intact.
final class RostaTerminal {
  private var tty: Int32

  func closeTTYForExec() {
    if tty >= 0 {
      close(tty)
      tty = -1
    }
  }

  init() throws {
    var input = stat()
    var output = stat()
    guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1,
          fstat(STDIN_FILENO, &input) == 0, fstat(STDOUT_FILENO, &output) == 0,
          input.st_rdev == output.st_rdev, let path = ttyname(STDIN_FILENO)
    else { throw RostaError("Attach needs a terminal on stdin and stdout.") }
    tty = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    var reopened = stat()
    guard tty >= 0, fstat(tty, &reopened) == 0, reopened.st_rdev == input.st_rdev else {
      throw RostaError("Cannot open the terminal.")
    }
    let foreground = tcgetpgrp(tty)
    guard foreground < 0 || foreground == getpgrp() else { throw RostaError("Attach needs a foreground terminal.") }
  }

  deinit {
    if tty >= 0 {
      close(tty)
    }
  }

  func dimensions() throws -> [UInt8] {
    var size = winsize()
    guard ioctl(tty, UInt(TIOCGWINSZ), &size) == 0, size.ws_col > 0, size.ws_row > 0 else {
      throw RostaError("Cannot read terminal size.")
    }
    return [UInt8(min(size.ws_col, 160)), UInt8(min(size.ws_row, 64))]
  }

  func run(_ socket: Int32, initialSize: [UInt8], isCurrent: () -> Bool) throws {
    let signals = try RostaSignals()
    // Keep signal handling in force until the terminal is restored, including during failed writes.
    defer { withExtendedLifetime(signals) {} }
    var saved = termios()
    guard tcgetattr(tty, &saved) == 0 else { throw RostaError("Cannot read terminal mode.") }
    var raw = saved
    cfmakeraw(&raw)
    guard tcflush(tty, TCIFLUSH) == 0,
          tcsetattr(tty, TCSANOW, &raw) == 0 else { throw RostaError("Cannot enter raw mode.") }
    defer {
      // Leave the child's alternate screen, mouse, cursor and paste modes behind on detach.
      let resetMouse = "\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1006l"
      let resetDisplay = "\u{1B}[?2004l\u{1B}[?25h\u{1B}[0m\u{1B}[?1049l"
      try? Self.writeAll(Array((resetMouse + resetDisplay).utf8), to: tty)
      // TCSAFLUSH waits for output to drain. An SSH or PTY reader may have stopped reading.
      _ = tcflush(tty, TCIFLUSH)
      while tcsetattr(tty, TCSANOW, &saved) < 0, errno == EINTR {}
    }
    try Self.writeAll(Array("\u{1B}[?1049h\u{1B}[H".utf8), to: tty)
    try relay(socket, signals: signals, initialSize: initialSize, isCurrent: isCurrent)
  }

  private func relay(_ socket: Int32, signals: RostaSignals, initialSize: [UInt8], isCurrent: () -> Bool) throws {
    var descriptors = [signals.queue, socket, tty].map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
    var bytes = [UInt8](repeating: 0, count: 4096)
    // Re-read the size after installing SIGWINCH handling to cover a resize during the handshake.
    if try dimensions() != initialSize {
      try resize(socket, isCurrent: isCurrent)
    }
    while true {
      let ready = poll(&descriptors, 3, -1)
      if ready < 0, errno == EINTR {
        continue
      }
      guard ready > 0 else { throw RostaError("Terminal poll failed.") }
      if descriptors[0].revents != 0 {
        guard try signals.resizeOnly() else { return }
        try resize(socket, isCurrent: isCurrent)
      }
      if descriptors[1].revents != 0, try !displayOutput(from: socket, buffer: &bytes) {
        return
      }
      if descriptors[2].revents != 0, try !forwardInput(to: socket, isCurrent: isCurrent) {
        return
      }
    }
  }

  private func displayOutput(from socket: Int32, buffer: inout [UInt8]) throws -> Bool {
    let count = PlatformC.read(socket, &buffer, buffer.count)
    if count > 0 {
      try Self.writeAll(buffer.prefix(count), to: tty)
      return true
    }
    guard count >= 0 || errno == EAGAIN || errno == EINTR else { throw RostaError("rosta disconnected.") }
    return count != 0
  }

  private func forwardInput(to socket: Int32, isCurrent: () -> Bool) throws -> Bool {
    var bytes = [UInt8](repeating: 0, count: 1024)
    let count = PlatformC.read(tty, &bytes, bytes.count)
    if count < 0, errno == EAGAIN || errno == EINTR {
      return true
    }
    guard count > 0 else { return false }
    let input = bytes.prefix(count).prefix { $0 != 0x1D }
    if !input.isEmpty {
      guard isCurrent() else { throw RostaError("Session changed during attach.") }
      try Self.writeAll(input.flatMap { [1, 0x49, $0, 0] }, to: socket)
    }
    return input.count == count
  }

  private func resize(_ socket: Int32, isCurrent: () -> Bool) throws {
    guard isCurrent() else { throw RostaError("Session changed during attach.") }
    try Self.writeAll([1, 0x52] + dimensions(), to: socket)
  }

  /// Both descriptors are nonblocking. A stalled terminal or keeper cannot hold raw mode indefinitely.
  private static func writeAll(_ bytes: some ContiguousBytes, to fd: Int32) throws {
    try bytes.withUnsafeBytes { buffer in
      guard let start = buffer.baseAddress else { return }
      var offset = 0
      let deadline = ContinuousClock.now + .seconds(2)
      while offset < buffer.count {
        guard ContinuousClock.now < deadline else { throw RostaError("Terminal write timed out.") }
        let count = PlatformC.write(fd, start + offset, buffer.count - offset)
        if count > 0 {
          offset += count
        } else if count < 0, errno == EAGAIN {
          var pending = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
          _ = poll(&pending, 1, 50)
        } else if count >= 0 || errno != EINTR {
          throw RostaError("Terminal write failed.")
        }
      }
    }
  }
}

#if canImport(Darwin)
  /// Kqueue receives ignored signals process-wide, even when Swift runs the CLI on a worker thread.
  private final class RostaSignals {
    let queue: Int32
    private var previous: [(Int32, sigaction)] = []

    init() throws {
      queue = kqueue()
      guard queue >= 0 else { throw RostaError("Cannot monitor terminal signals.") }
      for number in [SIGWINCH, SIGHUP, SIGINT, SIGQUIT, SIGTERM, SIGTSTP, SIGPIPE, SIGTTIN, SIGTTOU, SIGUSR1, SIGUSR2] {
        var change = kevent(
          ident: UInt(number), filter: Int16(EVFILT_SIGNAL), flags: UInt16(EV_ADD),
          fflags: 0, data: 0, udata: nil
        )
        var ignore = sigaction()
        ignore.__sigaction_u.__sa_handler = SIG_IGN
        var old = sigaction()
        guard kevent(queue, &change, 1, nil, 0, nil) == 0, sigaction(number, &ignore, &old) == 0 else {
          throw RostaError("Cannot monitor terminal signals.")
        }
        previous.append((number, old))
      }
    }

    deinit {
      for (number, var old) in previous {
        sigaction(number, &old, nil)
      }
      if queue >= 0 {
        close(queue)
      }
    }

    func resizeOnly() throws -> Bool {
      var event = kevent()
      var now = timespec()
      let count = kevent(queue, nil, 0, &event, 1, &now)
      guard count == 1 else { throw RostaError("Cannot read terminal signal.") }
      return event.ident == UInt(SIGWINCH)
    }
  }
#else
  private let rostaSignalPipeWriteFD = Atomic<Int32>(-1)

  private func rostaSignalHandler(_ signalNumber: Int32) {
    let fd = rostaSignalPipeWriteFD.load(ordering: .relaxed)
    guard fd >= 0 else { return }
    var code = UInt8(truncatingIfNeeded: signalNumber)
    _ = PlatformC.write(fd, &code, 1)
  }

  /// Self-pipe signal monitor for Linux, where kqueue is absent.
  private final class RostaSignals {
    let queue: Int32
    private let writeEnd: Int32
    private let watched = [
      SIGWINCH,
      SIGHUP,
      SIGINT,
      SIGQUIT,
      SIGTERM,
      SIGTSTP,
      SIGPIPE,
      SIGTTIN,
      SIGTTOU,
      SIGUSR1,
      SIGUSR2,
    ]

    init() throws {
      var ends: [Int32] = [-1, -1]
      guard pipe(&ends) == 0 else { throw RostaError("Cannot monitor terminal signals.") }
      queue = ends[0]
      writeEnd = ends[1]
      for fd in ends {
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
      }
      rostaSignalPipeWriteFD.store(writeEnd, ordering: .relaxed)
      for number in watched {
        _ = signal(number, rostaSignalHandler)
      }
    }

    deinit {
      for number in watched {
        _ = signal(number, SIG_DFL)
      }
      rostaSignalPipeWriteFD.store(-1, ordering: .relaxed)
      if queue >= 0 {
        close(queue)
      }
      if writeEnd >= 0 {
        close(writeEnd)
      }
    }

    func resizeOnly() throws -> Bool {
      var code: UInt8 = 0
      let count = PlatformC.read(queue, &code, 1)
      guard count == 1 else { throw RostaError("Cannot read terminal signal.") }
      return Int32(code) == SIGWINCH
    }
  }
#endif

/// Optional `execv` handoff from `tamok-host rosta attach` to the minimal native `rosta-attach` relay (~0.3 MiB).
enum RostaNativeAttach {
  static func resolveExecutable(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    if environment["TAMOK_ROSTA_ATTACH_SWIFT"] == "1" {
      return nil
    }
    var candidates: [String] = []
    if let explicit = environment["TAMOK_ROSTA_ATTACH_EXECUTABLE"], !explicit.isEmpty {
      candidates.append((explicit as NSString).expandingTildeInPath)
    }
    if let argv0 = CommandLine.arguments.first, !argv0.isEmpty {
      let resolved = URL(fileURLWithPath: argv0).resolvingSymlinksInPath().deletingLastPathComponent()
      candidates.append(resolved.appending(path: "rosta-attach").path)
    }
    let home = environment["HOME"] ?? NSHomeDirectory()
    candidates.append(URL(fileURLWithPath: home).appending(path: ".local/bin/rosta-attach").path)
    return candidates.first(where: isVerifiedExecutable)
  }

  static func isVerifiedExecutable(_ path: String) -> Bool {
    guard path.hasPrefix("/") else { return false }
    var info = stat()
    guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o022 == 0,
          info.st_uid == geteuid() || info.st_uid == 0, access(path, X_OK) == 0
    else { return false }
    #if canImport(Security)
      var binary: SecStaticCode?
      guard let expected = KeeperSigning.requirement(identifier: KeeperSigning.rostaAttachIdentifier),
            SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &binary) == errSecSuccess, let binary
      else { return false }
      return SecStaticCodeCheckValidity(binary, [.noNetworkAccess], expected) == errSecSuccess
    #else
      return true
    #endif
  }

  /// Replaces the current `tamok-host` process with `rosta-attach` using the already-granted socket descriptor.
  /// Returns only if `rosta-attach` is unavailable or `execv` fails, letting the Swift relay run instead.
  static func tryExec(
    socketFD: Int32, endpoint: KeeperDirectory.Endpoint, size: [UInt8], terminal: RostaTerminal
  ) {
    guard size.count == 2, let executable = resolveExecutable() else { return }
    let flags = fcntl(socketFD, F_GETFD)
    guard flags >= 0, fcntl(socketFD, F_SETFD, flags & ~FD_CLOEXEC) == 0 else { return }
    let args = [
      executable, "--fd", "\(socketFD)", "--socket", endpoint.path,
      "--dev", "\(UInt64(endpoint.device))", "--ino", "\(UInt64(endpoint.inode))",
      "--cols", "\(size[0])", "--rows", "\(size[1])",
    ]
    var cArgs: [UnsafeMutablePointer<CChar>?] = args.map { strdup($0) }
    cArgs.append(nil)
    defer {
      for ptr in cArgs where ptr != nil {
        free(ptr)
      }
    }
    terminal.closeTTYForExec()
    _ = execv(executable, &cArgs)
    _ = fcntl(socketFD, F_SETFD, flags)
  }
}
