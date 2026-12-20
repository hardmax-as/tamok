import Foundation

/// What onboarding shows for a terminal whose sessions Tamok can only see after the user opts in (TAM-50).
/// `tamok-host` reports such a tool as found but waiting for a setting (`SourceProbe.Status.needsSetup`);
/// Tamok never changes the setting itself. Verified against kitty 0.51.1 and cmux 0.65.2 on 2026-11-28
/// (docs/versions/2026-11-28-kitty-remote-control.md, docs/versions/2026-11-28-cmux-api.md).
public struct SourceSetupGuide: Equatable, Sendable {
  /// The adapter id (`SessionSummary.source`).
  public var sourceId: String
  public var title: String
  /// One or two sentences: why Tamok cannot see the tool yet.
  public var why: String
  /// What the user does, in order.
  public var steps: [String]
  /// Lines to copy into the tool's config file, shown in a monospaced block (empty when there are none).
  public var configLines: [String]
  /// What the setting allows, so the user can decide.
  public var privacy: String

  public static let kitty = SourceSetupGuide(
    sourceId: "kitty",
    title: "Turn on remote control in kitty",
    why: "kitty lets other programs see and type into its windows only through a remote-control socket, which "
      + "is off by default. Tamok found kitty running without one.",
    steps: [
      "Open kitty's config file, ~/.config/kitty/kitty.conf (in kitty, Cmd+, opens it; create it if it is missing).",
      "Add the two lines below.",
      "Quit kitty completely and open it again. kitty reads these settings only when it starts.",
    ],
    configLines: ["allow_remote_control socket-only", "listen_on unix:/tmp/kitty-{kitty_pid}"],
    privacy: "socket-only accepts commands only from programs running as you that can open the socket; programs "
      + "inside kitty windows cannot use escape codes to control kitty. Tamok reads windows freely and types "
      + "only when you tap. Password mode is not supported: Tamok sends no password, so kitty refuses it."
  )

  public static let cmux = SourceSetupGuide(
    sourceId: "cmux",
    title: "Let Tamok connect to cmux",
    why: "cmux accepts control only from processes it started itself (\"cmux processes only\", its default), so "
      + "it refuses tamok-host. Tamok found cmux running in that mode.",
    steps: [
      "In cmux, open Settings › Automation.",
      "Set Socket Control Mode to Automation mode.",
      "If Tamok does not list your cmux tabs within 15 seconds, quit cmux and open it again.",
    ],
    configLines: [#""automation": { "socketControlMode": "automation" }"#],
    privacy: "Automation mode lets other apps running as your Mac user control cmux, not other users (the socket "
      + "stays private to you). Do not choose Full open access: it opens cmux to every local user. Tamok reads "
      + "your tabs freely and types only when you tap."
  )

  public static let all = [kitty, cmux]

  public static func guide(for sourceId: String) -> SourceSetupGuide? {
    all.first { $0.sourceId == sourceId }
  }
}
