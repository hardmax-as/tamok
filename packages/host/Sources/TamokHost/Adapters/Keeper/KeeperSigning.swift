import Foundation
#if canImport(Security)
  import Security
#endif

/// Who a managed keeper and its host trust (TAM-200, TAM-206): code signed by the project's team with an exact
/// identifier, without the runtime exceptions that reopen a process. Either of the team's two Apple certificate kinds
/// signs it: Apple Development (the installed host, `scripts/sign-host`) or Developer ID Application (the release's
/// bundled host, `build-dmg --release`). Both belong to team QS22KUQ4QT, so accepting either adds no signer. The same
/// policy covers the host a keeper accepts (`prototypes/keeper-m0/peer.c` holds it; KeeperSigningTests compares the
/// two) and the keeper executable a host launches, whatever kind signed that host. The running host must also have
/// the hardened runtime in force (`HardenedRuntime.isEnforced`).
enum KeeperSigning {
  /// The code-signing identifier of a trusted host: `scripts/sign-host` and `build-dmg` both sign with it.
  static let hostIdentifier = "com.hardmax.tamok-host"
  /// The code-signing identifier of the Tamok Workspace macOS app allowed to attach directly to Rosta terminals.
  static let workspaceIdentifier = "com.hardmax.tamok.workspace"
  /// The code-signing identifier of the minimal native `rosta-attach` CLI helper.
  static let rostaAttachIdentifier = "com.hardmax.tamok-rosta"
  /// The code-signing identifier of the keeper executable a host launches for a managed shell.
  static let keeperIdentifier = "com.hardmax.tamok-keeper.start-v1"
  static let team = "QS22KUQ4QT"

  /// Apple Development under Apple's WWDR intermediate, or Developer ID Application under its own intermediate.
  static let certificateKinds = "((certificate 1[field.1.2.840.113635.100.6.2.1] exists "
    + "and certificate leaf[field.1.2.840.113635.100.6.1.12] exists) "
    + "or (certificate 1[field.1.2.840.113635.100.6.2.6] exists "
    + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists))"

  /// `team` is a parameter only so a test can show the team clause decides.
  static func policy(identifier: String, team: String = team) -> String {
    #"anchor apple generic and identifier ""# + identifier + #"" "#
      + #"and certificate leaf[subject.OU] = ""# + team + #"" and "# + certificateKinds + " and "
      + HardenedRuntime.noExceptions
  }

  /// Policy for local interactive terminal attach peers (`'L'` / controlling `'F'`): the signed host, Workspace app,
  /// or minimal native `rosta-attach` helper under the exact same team, certificate and hardened-runtime rules.
  static func terminalPeerPolicy(team: String = team) -> String {
    #"anchor apple generic and (identifier ""# + hostIdentifier
      + #"" or identifier ""# + workspaceIdentifier
      + #"" or identifier ""# + rostaAttachIdentifier + #"") "#
      + #"and certificate leaf[subject.OU] = ""# + team + #"" and "# + certificateKinds + " and "
      + HardenedRuntime.noExceptions
  }

  #if canImport(Security)
    static func requirement(identifier: String, team: String = team) -> SecRequirement? {
      var result: SecRequirement?
      guard SecRequirementCreateWithString(policy(identifier: identifier, team: team) as CFString, [], &result) ==
        errSecSuccess else { return nil }
      return result
    }
  #endif
}
