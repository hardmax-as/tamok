import Foundation
import ServiceManagement
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HostSetupTests {
  private final class Fixture {
    var status = SMAppService.Status.notRegistered
    var registers = 0
    var removals = 0
    var conflict: String?
    var port: Int?
    var failDisable = false
    var failEnable = false
    var needsApproval = true

    func model() -> HostSetup {
      HostSetup(service: HostServiceActions(status: { self.status }, register: {
        self.registers += 1
        if self.failEnable {
          throw CocoaError(.userCancelled)
        }
        self.status = self.needsApproval ? .requiresApproval : .enabled
        if self.needsApproval {
          throw CocoaError(.userCancelled)
        }
      }, unregister: {
        self.removals += 1
        if self.failDisable {
          throw CocoaError(.userCancelled)
        }
        self.status = .notRegistered
      }, conflict: { self.conflict }, healthyPort: { self.port }))
    }
  }

  @Test func freshEnableCanRetryAfterRegistrationFailure() async {
    let fixture = Fixture()
    fixture.needsApproval = false
    fixture.failEnable = true
    let model = fixture.model()
    await model.refresh()
    await model.enable()
    #expect(model.state == .disabled && model.errorMessage != nil)
    fixture.failEnable = false
    fixture.port = 50124
    await model.enable()
    #expect(model.state == .healthy(50124) && model.errorMessage == nil)
    await model.disable()
    await model.refresh()
    #expect(model.state == .disabled && fixture.registers == 2 && fixture.removals == 1)
  }

  @Test func approvalHealthDisableAndRetry() async {
    let fixture = Fixture()
    let model = fixture.model()
    await model.refresh()
    #expect(model.state == .disabled && fixture.registers == 0)
    await model.enable()
    await model.enable()
    #expect(fixture.registers == 1 && model.state == .approval && model.errorMessage == nil)
    fixture.status = .enabled
    await model.refresh()
    #expect(model.state == .waiting)
    fixture.port = 50123
    await model.refresh()
    #expect(model.state == .healthy(50123))
    fixture.conflict = "Legacy install"
    fixture.failDisable = true
    await model.disable()
    #expect(model.errorMessage != nil && model.state.canDisable)
    fixture.failDisable = false
    await model.disable()
    #expect(model.state == .conflict("Legacy install") && fixture.removals == 2)
    await model.enable()
    #expect(fixture.registers == 1)
  }

  @Test func enableRechecksConflictAndPendingApprovalCanBeCancelled() async {
    let fixture = Fixture()
    let model = fixture.model()
    await model.refresh()
    fixture.conflict = "Existing listener"
    await model.enable()
    #expect(fixture.registers == 0 && model.state == .conflict("Existing listener"))
    fixture.conflict = nil
    await model.refresh()
    await model.enable()
    await model.disable()
    #expect(model.state == .disabled && fixture.removals == 1)
  }

  @Test func onlySingleLoopbackListenerAndTopLevelJobPIDAreAccepted() {
    #expect(BundledHostInstallation.jobPID(Data("\t\tpid = 1\n\tpid = 339\n".utf8)) == 339)
    #expect(BundledHostInstallation.jobPID(Data("\t\tpid = 1\n".utf8)) == nil)
    #expect(BundledHostInstallation.loopbackPort(Data("p339\nf5\nn127.0.0.1:50001\n".utf8)) == 50001)
    for bad in ["n*:47800", "n[::1]:47800", "n127.0.0.1:0", "n127.0.0.1:123\nn*:123"] {
      #expect(BundledHostInstallation.loopbackPort(Data(bad.utf8)) == nil)
    }
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_HOST"] != nil))
  func healthRequiresTheExpectedExecutableAndItsLiveSocket() async throws {
    let binary = try URL(filePath: #require(ProcessInfo.processInfo.environment["TAMOK_TEST_HOST"]))
    let host = try DisposableHost(binary: binary, name: "Local setup fixture")
    defer { #expect(throws: Never.self) { try host.remove() } }
    let installation = BundledHostInstallation(
      app: host.directory.appending(path: "Test.app"), home: host.directory, identifier: "local.test"
    )
    try await host.start()
    let pid = try #require(host.processID)
    let job = Data("\tpid = \(pid)\n".utf8)
    #expect(installation.healthyPort(jobInfo: job) == nil)
    let fm = FileManager.default
    try fm.createDirectory(at: installation.helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: installation.helper, withDestinationURL: binary)
    let port = try #require(installation.healthyPort(jobInfo: job))
    #expect(host.address == "http://127.0.0.1:\(port)")
    host.stop()
    #expect(installation.healthyPort(jobInfo: job) == nil)
  }

  @Test func developerInstallAndMountedAppArePreserved() throws {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? fm.removeItem(at: home) }
    let installation = BundledHostInstallation(
      app: home.appending(path: "Applications/Tamok Workspace.app"), home: home, identifier: "local.fixture"
    )
    try fm.createDirectory(at: installation.helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: installation.helper)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installation.helper.path)
    #expect(installation.fileConflict == nil)
    let old = home.appending(path: "Library/LaunchAgents/com.hardmax.tamok-host.plist")
    try fm.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("existing".utf8).write(to: old)
    #expect(installation.fileConflict != nil)
    #expect(try String(contentsOf: old, encoding: .utf8) == "existing")
    #expect(BundledHostInstallation(app: home, home: home, identifier: "local.fixture").fileConflict != nil)
  }

  @Test func notFoundStatusSurfacesExistingHostConflictBeforeUnavailable() async {
    let fixture = Fixture()
    fixture.status = .notFound
    fixture.conflict = "An existing Tamok host installation or data folder was found."
    let model = fixture.model()
    await model.refresh()
    #expect(model.state == .conflict("An existing Tamok host installation or data folder was found."))

    fixture.conflict = nil
    await model.refresh()
    #expect(model.state == .unavailable)
  }
}
