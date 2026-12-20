/// How long a test in this target waits for state it needs (a fixture snapshot, a catalog, a subprocess
/// measurement) before it fails.
///
/// Swift Testing runs the whole package in parallel, and these tests share the main actor with each other and
/// the machine with simulator lanes and builds. A wait that takes milliseconds alone can then take seconds, so
/// short deadlines failed only under load. A passing wait returns as soon as its condition holds; the deadline
/// only bounds how long a real hang takes to fail.
enum Readiness {
  static let deadline: Duration = .seconds(30)
  /// For a step that waits on another process or a shared system service: a subprocess the test starts through
  /// zmx, or Launch Services lookups that queue behind other tests' lookups on one dispatch queue. Under a load
  /// average of 100 or more, such a step overran `deadline` on 6 December 2026.
  static let slowStep: Duration = .seconds(90)
}
