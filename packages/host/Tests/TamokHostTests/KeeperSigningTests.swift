#if canImport(Security)
  import Foundation
  import Security
  @testable import TamokHost
  import Testing

  /// TAM-206: a keeper trusts the project's host, and a host the keeper executable it launches, when either is signed
  /// by
  /// team QS22KUQ4QT with Apple Development or Developer ID Application. Nothing else gets looser. Real signatures come
  /// from opt-in paths, because only Apple-issued certificates can satisfy `anchor apple generic`:
  /// - `TAMOK_TEST_SIGNED_HOST`: signed by `scripts/sign-host` (Apple Development).
  /// - `TAMOK_TEST_DEVELOPER_ID_HOST`: the bundled host from `build-dmg --release` (Developer ID).
  /// - `TAMOK_TEST_WRONG_IDENTIFIER_HOST`: a project-signed host with another identifier.
  /// - `TAMOK_TEST_APPLE_DEVELOPMENT_KEEPER`, `TAMOK_TEST_DEVELOPER_ID_KEEPER`: keeper executables signed as
  ///   `com.hardmax.tamok-keeper.start-v1` with each certificate kind.
  @Suite(.timeLimit(.minutes(5)))
  struct KeeperSigningTests {
    private static let environment = ProcessInfo.processInfo.environment

    private func code(_ path: String) throws -> SecStaticCode {
      var code: SecStaticCode?
      try #require(SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &code) == errSecSuccess)
      return try #require(code)
    }

    private func satisfies(
      _ path: String, identifier: String = KeeperSigning.hostIdentifier, team: String = KeeperSigning.team
    ) throws -> Bool {
      let requirement = try #require(KeeperSigning.requirement(identifier: identifier, team: team))
      return try SecStaticCodeCheckValidity(code(path), [.noNetworkAccess], requirement) == errSecSuccess
    }

    /// The keeper's verifier is C; the host's own check is Swift. The two must be the same requirement.
    @Test func theKeeperAndTheHostHoldTheSameRequirement() throws {
      let source = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../../prototypes/keeper-m0/peer.c").standardizedFileURL
      let text = try String(contentsOf: source, encoding: .utf8)
      let production = try #require(text.components(separatedBy: "#else").last?.components(separatedBy: "#endif").first)
      // The keeper loads CoreFoundation at its first check, so the policy is a C string literal there, not a CFSTR.
      let literal = try #require(production.firstMatch(of: #/const char \*text =((?:\s*"(?:[^"\\]|\\.)*")+);/#)?.1)
      let policy = literal.matches(of: #/"((?:[^"\\]|\\.)*)"/#).map { String($0.1) }.joined()
        .replacingOccurrences(of: #"\""#, with: #"""#)
      #expect(policy == KeeperSigning.policy(identifier: KeeperSigning.hostIdentifier))
      var requirement: SecRequirement?
      #expect(SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess)

      let terminalLiteral = try #require(
        production.firstMatch(of: #/const char \*terminal_text =((?:\s*"(?:[^"\\]|\\.)*")+);/#)?.1
      )
      let terminalPolicy = terminalLiteral.matches(of: #/"((?:[^"\\]|\\.)*)"/#).map { String($0.1) }.joined()
        .replacingOccurrences(of: #"\""#, with: #"""#)
      #expect(terminalPolicy == KeeperSigning.terminalPeerPolicy())
      var terminalRequirement: SecRequirement?
      #expect(SecRequirementCreateWithString(terminalPolicy as CFString, [], &terminalRequirement) == errSecSuccess)
    }

    @Test(.enabled(if: environment["TAMOK_TEST_SIGNED_HOST"] != nil))
    func anAppleDevelopmentHostPasses() throws {
      #expect(try satisfies(#require(Self.environment["TAMOK_TEST_SIGNED_HOST"])))
    }

    @Test(.enabled(if: environment["TAMOK_TEST_DEVELOPER_ID_HOST"] != nil))
    func aDeveloperIDHostPasses() throws {
      #expect(try satisfies(#require(Self.environment["TAMOK_TEST_DEVELOPER_ID_HOST"])))
    }

    @Test(.enabled(if: environment["TAMOK_TEST_WRONG_IDENTIFIER_HOST"] != nil))
    func aProjectSignedHostWithAnotherIdentifierIsRefused() throws {
      #expect(try !satisfies(#require(Self.environment["TAMOK_TEST_WRONG_IDENTIFIER_HOST"])))
    }

    /// The team clause decides: the same real signature passes for team QS22KUQ4QT and fails for any other team, so a
    /// requirement that lost its team check would fail this test.
    @Test(.enabled(if: environment["TAMOK_TEST_DEVELOPER_ID_HOST"] != nil
        && environment["TAMOK_TEST_SIGNED_HOST"] != nil))
    func anotherTeamIsRefusedForEitherCertificateKind() throws {
      for variable in ["TAMOK_TEST_DEVELOPER_ID_HOST", "TAMOK_TEST_SIGNED_HOST"] {
        let host = try #require(Self.environment[variable])
        #expect(try satisfies(host), "\(variable)")
        #expect(try !satisfies(host, team: "A1B2C3D4E5"), "\(variable)")
      }
      #expect(KeeperSigning.policy(identifier: KeeperSigning.keeperIdentifier)
        .contains(#"certificate leaf[subject.OU] = "QS22KUQ4QT""#))
    }

    /// One policy covers the keeper executable whatever kind signed the host: a release host (Developer ID) still
    /// launches the Apple Development keeper a user already configured, and a Developer ID keeper too. Neither keeper
    /// passes as a host, and the host does not pass as a keeper.
    @Test(.enabled(if: environment["TAMOK_TEST_APPLE_DEVELOPMENT_KEEPER"] != nil
        && environment["TAMOK_TEST_DEVELOPER_ID_KEEPER"] != nil && environment["TAMOK_TEST_DEVELOPER_ID_HOST"] != nil))
    func aReleaseHostLaunchesAnExistingAppleDevelopmentKeeper() throws {
      let host = try #require(Self.environment["TAMOK_TEST_DEVELOPER_ID_HOST"])
      #expect(try satisfies(host) && !satisfies(host, identifier: KeeperSigning.keeperIdentifier))
      for variable in ["TAMOK_TEST_APPLE_DEVELOPMENT_KEEPER", "TAMOK_TEST_DEVELOPER_ID_KEEPER"] {
        let keeper = try #require(Self.environment[variable])
        #expect(try satisfies(keeper, identifier: KeeperSigning.keeperIdentifier), "\(variable)")
        #expect(try !satisfies(keeper), "\(variable) must not pass as a host")
        #expect(try !satisfies(keeper, identifier: KeeperSigning.keeperIdentifier, team: "A1B2C3D4E5"), "\(variable)")
      }
    }

    /// Apple's own platform binary carries another team (none), and an ad-hoc copy carries no Apple certificate.
    @Test func aPlatformBinaryOrAnAdHocCopyIsRefused() throws {
      #expect(try !satisfies("/bin/sleep"))
      let folder = FileManager.default.temporaryDirectory.appending(path: "tamok-signing-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: folder) }
      let copy = folder.appending(path: "tamok-host")
      try FileManager.default.copyItem(at: URL(filePath: "/bin/sleep"), to: copy)
      let codesign = Process()
      codesign.executableURL = URL(filePath: "/usr/bin/codesign")
      codesign.arguments = [
        "--force", "--sign", "-", "--identifier", KeeperSigning.hostIdentifier, "--options", "runtime", copy.path,
      ]
      codesign.standardError = FileHandle.nullDevice
      try codesign.run()
      codesign.waitUntilExit()
      try #require(codesign.terminationStatus == 0)
      #expect(try !satisfies(copy.path))
    }
  }
#endif
