import XCTest
import XCUIAutomation

/// The app under test, without the copy of the system log that XCTest asks for on stderr.
///
/// XCTest launches the app with `OS_ACTIVITY_DT_MODE=YES`, so every log line is also written to `xcodebuild`'s
/// terminal.
/// The accessibility code that answers element queries logs several lines per element on the app's main thread. On a
/// hosted CI Mac those writes blocked in 187 of 247 samples of a spindump taken during one query, and a query on the
/// start sheet took two to five seconds. The log itself is unchanged: Console and `log show` still have every line.
///
/// It has XCTest's own name on purpose, so every test in this target gets it and a new test cannot forget it. The
/// value has to be on the app: the test plan's environment only reaches the test runner.
final class XCUIApplication: XCUIAutomation.XCUIApplication {
  override func launch() {
    launchEnvironment["OS_ACTIVITY_DT_MODE"] = "NO"
    super.launch()
  }
}
