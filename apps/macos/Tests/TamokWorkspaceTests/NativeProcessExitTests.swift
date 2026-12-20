import Darwin
import Foundation
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  /// Launch Services can still report a terminated app as running in a SwiftPM test.
  /// Arm NOTE_EXIT before requesting quit so even an immediate exit belongs to this process.
  func observeExit(of pid: pid_t, requestQuit: () throws -> Void) async throws -> Int {
    let queue = kqueue()
    guard queue >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    defer { close(queue) }
    var watch = kevent(
      ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
      fflags: NOTE_EXIT | UInt32(NOTE_EXITSTATUS), data: 0, udata: nil
    )
    guard kevent(queue, &watch, 1, nil, 0, nil) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    try requestQuit()
    return try await wait("kernel exit for PID \(pid)", timeout: .seconds(60)) { () throws -> Int? in
      var event = kevent()
      var immediate = timespec()
      let count = kevent(queue, nil, 0, &event, 1, &immediate)
      if count == 0 || (count < 0 && errno == EINTR) {
        return nil
      }
      guard count == 1 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
      guard event.ident == UInt(pid), event.fflags & UInt32(NOTE_EXITSTATUS) != 0, event.flags & UInt16(EV_ERROR) == 0
      else { throw Failure(step: "unexpected process event for PID \(pid)") }
      return event.data
    }
  }

  /// The child exits when it reads a line, not at end of input. Other tests in the package start terminals with
  /// `forkpty`, whose children keep every descriptor that is not close-on-exec. A zmx started at the same moment
  /// held this pipe's write end, so `cat` never saw end of input and the wait ran out under load.
  @Test(arguments: [0, 7])
  func observesProcessExitWhileItsTerminalRemainsOpen(code: Int) async throws {
    var controllerFD: Int32 = -1
    var terminalFD: Int32 = -1
    try #require(openpty(&controllerFD, &terminalFD, nil, nil, nil) == 0)
    defer { close(controllerFD); close(terminalFD) }
    let child = Process()
    let input = ProcessLaunch.pipe()
    let pipe = [input.fileHandleForReading.fileDescriptor, input.fileHandleForWriting.fileDescriptor]
    for descriptor in [controllerFD, terminalFD] + pipe {
      try #require(fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0)
    }
    child.executableURL = URL(filePath: "/bin/sh")
    child.arguments = ["-c", "test -t 1 && read -r _ && exit \"$1\"", "fixture", String(code)]
    child.standardInput = input
    child.standardOutput = FileHandle(fileDescriptor: terminalFD, closeOnDealloc: false)
    try child.run()
    defer {
      if child.isRunning {
        child.terminate()
      }
      try? input.fileHandleForWriting.close()
    }
    let status = try await observeExit(of: child.processIdentifier) {
      try input.fileHandleForWriting.write(contentsOf: Data("quit\n".utf8))
    }
    child.waitUntilExit()
    #expect(child.terminationReason == .exit && child.terminationStatus == code)
    #expect(status == code << 8)
  }
}
