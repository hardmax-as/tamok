#if canImport(Security)
  import Foundation
  import Security
  @testable import TamokHost
  import Testing

  /// TAM-200: managed keepers trust only a host with the hardened runtime, and the install refuses a host without it.
  /// Ad-hoc copies of `/bin/sleep` stand in for signed hosts, with and without the runtime and its exceptions.
  @Suite(.timeLimit(.minutes(5)), .serialized)
  struct HardenedRuntimeTests {
    private struct Copy {
      let name: String
      let options: [String]
      let entitlement: String?
      let enforced: Bool
    }

    private let copies = [
      Copy(name: "plain", options: [], entitlement: nil, enforced: false),
      Copy(name: "runtime", options: ["--options", "runtime"], entitlement: nil, enforced: true),
      Copy(
        name: "debuggable",
        options: ["--options", "runtime"],
        entitlement: "com.apple.security.get-task-allow",
        enforced: false
      ),
      Copy(
        name: "no-library-validation",
        options: ["--options", "runtime"],
        entitlement: "com.apple.security.cs.disable-library-validation",
        enforced: false
      ),
      Copy(
        name: "dyld-variables",
        options: ["--options", "runtime"],
        entitlement: "com.apple.security.cs.allow-dyld-environment-variables",
        enforced: true
      ),
    ]

    private func signed(_ copy: Copy, in directory: URL) throws -> URL {
      let binary = directory.appending(path: "sleep-" + copy.name)
      try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: binary)
      var arguments = ["--force", "--sign", "-"] + copy.options
      if let entitlement = copy.entitlement {
        let plist = directory.appending(path: copy.name + ".plist")
        try PropertyListSerialization.data(fromPropertyList: [entitlement: true], format: .xml, options: 0)
          .write(to: plist)
        arguments += ["--entitlements", plist.path]
      }
      #expect(try run("/usr/bin/codesign", arguments + [binary.path]) == 0)
      return binary
    }

    @discardableResult
    private func run(_ executable: String, _ arguments: [String]) throws -> Int32 {
      let process = Process()
      process.executableURL = URL(filePath: executable)
      process.arguments = arguments
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus
    }

    private func directory() throws -> URL {
      let url = FileManager.default.temporaryDirectory.appending(path: "tamok-hardened-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      return url
    }

    @Test func onlyARunningRuntimeProcessWithLibraryValidationAndNoDebuggerIsEnforced() throws {
      let folder = try directory()
      defer { try? FileManager.default.removeItem(at: folder) }
      for copy in copies {
        let process = Process()
        process.executableURL = try signed(copy, in: folder)
        process.arguments = ["30"]
        try process.run()
        defer { process.terminate() }
        let code = try #require(HardenedRuntime.code(pid: process.processIdentifier))
        // The dyld-variables exception leaves the status alone. The requirement below refuses it.
        #expect(HardenedRuntime.isEnforced(on: code) == copy.enforced, "\(copy.name)")
      }
    }

    @Test func theRequirementRefusesEveryExceptionThatReopensTheHost() throws {
      let folder = try directory()
      defer { try? FileManager.default.removeItem(at: folder) }
      var requirement: SecRequirement?
      try #require(SecRequirementCreateWithString(HardenedRuntime.noExceptions as CFString, [], &requirement) == 0)
      for copy in copies {
        var code: SecStaticCode?
        try #require(SecStaticCodeCreateWithPath(signed(copy, in: folder) as CFURL, [], &code) == 0)
        let status = try SecStaticCodeCheckValidity(#require(code), [], requirement)
        #expect((status == errSecSuccess) == (copy.entitlement == nil), "\(copy.name)")
      }
    }

    @Test func theInstallCheckFailsWithoutTheRuntimeOrWithEntitlements() throws {
      let folder = try directory()
      defer { try? FileManager.default.removeItem(at: folder) }
      let script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../scripts/sign-host")
        .standardizedFileURL.path
      for copy in copies {
        let status = try run(script, ["--check", signed(copy, in: folder).path])
        let passes = copy.options.contains("runtime") && copy.entitlement == nil
        #expect((status == 0) == passes, "\(copy.name) exited \(status)")
      }
      let unsigned = folder.appending(path: "unsigned")
      try Data("#!/bin/sh\n".utf8).write(to: unsigned)
      #expect(try run(script, ["--check", unsigned.path]) != 0)
    }
  }
#endif
