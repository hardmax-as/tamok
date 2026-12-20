import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CIAlertRerunTests {
  @Test func recoveryAfterPendingKeepsTheSharedPRBaseline() throws {
    var alerts = CIAlerts()
    let time = Date(timeIntervalSince1970: 1000)
    #expect(try alerts.observe(CIAlertTests.session("pending"), at: time, enabled: true) == nil)
    #expect(try alerts.observe(CIAlertTests.session("failing"), at: time, enabled: true) != nil)
    let pending = try CIAlertTests.session("pending", id: "other")
    #expect(alerts.observe(pending, at: time.addingTimeInterval(599), enabled: true) == nil)
    #expect(alerts.observe(pending, at: time.addingTimeInterval(600), enabled: true) == nil)
    let passing = try CIAlertTests.session("passing", id: "other")
    let recovery = alerts.observe(passing, at: time.addingTimeInterval(600), enabled: true)
    #expect(recovery?.badge.checks == .passing, "A pending rerun must not erase the previous failure")
    #expect(try alerts
      .observe(CIAlertTests.session("passing"), at: time.addingTimeInterval(1200), enabled: true) == nil)
  }

  @Test func firstFailureIsSilentButItsRerunCanRecover() throws {
    var alerts = CIAlerts()
    let time = Date(timeIntervalSince1970: 1000)
    #expect(try alerts.observe(CIAlertTests.session("failing"), at: time, enabled: true) == nil)
    #expect(try alerts.observe(CIAlertTests.session("pending"), at: time, enabled: true) == nil)
    let passing = try CIAlertTests.session("passing")
    #expect(alerts.observe(passing, at: time.addingTimeInterval(600), enabled: true)?.badge.checks == .passing)
  }

  @Test func recoveryInsideCooldownIsConsumedBeforeAnotherRerun() throws {
    var alerts = CIAlerts()
    let time = Date(timeIntervalSince1970: 1000)
    #expect(try alerts.observe(CIAlertTests.session("pending"), at: time, enabled: true) == nil)
    #expect(try alerts.observe(CIAlertTests.session("failing"), at: time, enabled: true) != nil)
    for file in ["pending", "passing"] {
      #expect(try alerts.observe(CIAlertTests.session(file), at: time.addingTimeInterval(599), enabled: true) == nil)
    }
    for file in ["pending", "passing", "passing"] {
      #expect(try alerts.observe(CIAlertTests.session(file), at: time.addingTimeInterval(600), enabled: true) == nil)
    }
  }

  @Test func disabledRecoveryIsConsumedBeforeReenabling() throws {
    var alerts = CIAlerts()
    let time = Date(timeIntervalSince1970: 1000)
    #expect(try alerts.observe(CIAlertTests.session("pending"), at: time, enabled: true) == nil)
    #expect(try alerts.observe(CIAlertTests.session("failing"), at: time, enabled: true) != nil)
    for file in ["pending", "passing"] {
      #expect(try alerts.observe(CIAlertTests.session(file), at: time.addingTimeInterval(600), enabled: false) == nil)
    }
    for file in ["pending", "passing"] {
      #expect(try alerts.observe(CIAlertTests.session(file), at: time.addingTimeInterval(1200), enabled: true) == nil)
    }
    #expect(try alerts
      .observe(CIAlertTests.session("failing"), at: time.addingTimeInterval(1200), enabled: true) != nil)
    #expect(try alerts
      .observe(CIAlertTests.session("pending"), at: time.addingTimeInterval(1800), enabled: true) == nil)
    let passing = try CIAlertTests.session("passing")
    #expect(alerts.observe(passing, at: time.addingTimeInterval(1800), enabled: true)?.badge.checks == .passing)
  }
}
