import Foundation
#if canImport(Security)
  import Security
#endif

/// TAM-200: a host process that managed keepers trust must run with the hardened runtime. Without it a same-user
/// process can load its own code into the host (`DYLD_INSERT_LIBRARIES`, a library signed by anyone, a debugger's
/// task port) and pass the keeper's identity check. The keeper's verifier (`prototypes/keeper-m0/peer.c`) applies
/// the same rule to the host it accepts. docs/versions/2026-12-05-host-hardened-runtime.md.
enum HardenedRuntime {
  /// Kernel code-signing status bits (xnu `cs_blobs.h`) in `kSecCodeInfoStatus`.
  static let valid: UInt32 = 0x1
  static let getTaskAllow: UInt32 = 0x4
  static let forcedLibraryValidation: UInt32 = 0x10
  static let runtime: UInt32 = 0x10000

  /// Requirement clauses that refuse the runtime's exceptions that reopen a process to injected code or a debugger.
  static let noExceptions = #"!(entitlement["com.apple.security.get-task-allow"] exists) "#
    + #"and !(entitlement["com.apple.security.cs.allow-dyld-environment-variables"] exists) "#
    + #"and !(entitlement["com.apple.security.cs.disable-library-validation"] exists)"#

  /// Pure status-bit evaluation: requires valid signature, hardened runtime, forced library validation,
  /// and no `get-task-allow`.
  static func isEnforced(flags: UInt32) -> Bool {
    let required = valid | runtime | forcedLibraryValidation
    return flags & required == required && flags & getTaskAllow == 0
  }

  #if canImport(Security)
    /// Kernel code-signing status flags (`kSecCodeInfoStatus`) for a running process, or nil if unavailable.
    static func statusFlags(on code: SecCode) -> UInt32? {
      var info: CFDictionary?
      // SecCode and SecStaticCode are the same CF type family: C passes a running code here directly, and only a
      // running code has a dynamic status.
      let running = unsafeBitCast(code, to: SecStaticCode.self)
      guard SecCodeCopySigningInformation(running, SecCSFlags(rawValue: kSecCSDynamicInformation), &info) ==
        errSecSuccess,
        let status = (info as? [String: Any])?[kSecCodeInfoStatus as String] as? NSNumber else { return nil }
      return status.uint32Value
    }

    /// True when running `code` has the hardened runtime and library validation in force, and no debugger may take
    /// its task port.
    static func isEnforced(on code: SecCode) -> Bool {
      guard let flags = statusFlags(on: code) else { return false }
      return isEnforced(flags: flags)
    }

    /// The running process `pid`, for the checks above.
    static func code(pid: pid_t) -> SecCode? {
      var code: SecCode?
      let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
      guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess else { return nil }
      return code
    }
  #endif
}
