import Foundation
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(2)))
struct SSHWorktreeTests {
  @Test func validatesHostsPathsAndPortsAndRejectsInjection() throws {
    #expect(SSHWorktreeCommand.isValidHost("devbox"))
    #expect(SSHWorktreeCommand.isValidHost("alice@100.64.0.10"))
    #expect(SSHWorktreeCommand.isValidHost("build-01.tailnet.ts.net"))
    #expect(!SSHWorktreeCommand.isValidHost(""))
    #expect(!SSHWorktreeCommand.isValidHost("-oProxyCommand=evil"))
    #expect(!SSHWorktreeCommand.isValidHost("host; rm -rf /"))
    #expect(!SSHWorktreeCommand.isValidHost("host name"))

    #expect(SSHWorktreeCommand.isValidRemotePath("~/src/my-repo"))
    #expect(SSHWorktreeCommand.isValidRemotePath("/srv/repos/project"))
    #expect(!SSHWorktreeCommand.isValidRemotePath(""))
    #expect(!SSHWorktreeCommand.isValidRemotePath("--upload-pack=evil"))
    #expect(!SSHWorktreeCommand.isValidRemotePath("/tmp/bad\nline"))

    #expect(SSHWorktreeCommand.isValidPort(nil))
    #expect(SSHWorktreeCommand.isValidPort(22))
    #expect(SSHWorktreeCommand.isValidPort(2222))
    #expect(!SSHWorktreeCommand.isValidPort(0))
    #expect(!SSHWorktreeCommand.isValidPort(70000))

    let badTarget = SSHWorktreeTarget(host: "-oProxyCommand=id", remotePath: "~/repo")
    #expect(throws: SSHWorktreeError.invalidHost) {
      _ = try SSHWorktreeCommand.discoveryArguments(for: badTarget)
    }
  }

  @Test func buildsSafeDiscoveryArgumentsAndInteractiveShellScript() throws {
    let target = SSHWorktreeTarget(host: "alice@devbox", remotePath: "~/repos/it's-here", port: 2222)
    let args = try SSHWorktreeCommand.discoveryArguments(for: target)
    #expect(args == [
      "-o", "BatchMode=yes",
      "-o", "ConnectTimeout=5",
      "-p", "2222",
      "--", "alice@devbox",
      "git -C ~/'repos/it'\\''s-here' worktree list --porcelain",
    ])

    let script = try SSHWorktreeCommand.interactiveShellScript(
      target: target, worktreePath: "/srv/worktrees/feat-1"
    )
    #expect(script.hasPrefix("exec /usr/bin/ssh -t -p 2222 -- 'alice@devbox' "))
    #expect(script.contains("'/srv/worktrees/feat-1'"))
    #expect(script.contains("exec \"${SHELL:-/bin/sh}\" -l"))
  }

  @Test func parsesGitWorktreeListPorcelainOutput() {
    let porcelain = """
    worktree /srv/repos/app
    HEAD 1234567890abcdef
    branch refs/heads/main

    worktree /srv/repos/app-feat
    HEAD fedcba0987654321
    branch refs/heads/feat/ssh-support

    worktree /srv/repos/app-detached
    HEAD aaaaaaaaaaaaaaaa
    detached
    """
    let parsed = SSHWorktreeCommand.parseWorktreePorcelain(porcelain)
    #expect(parsed.count == 3)
    #expect(parsed[0].path == "/srv/repos/app" && parsed[0].branch == "main" && parsed[0].displayName == "main")
    #expect(parsed[1].path == "/srv/repos/app-feat" && parsed[1].branch == "feat/ssh-support")
    #expect(parsed[2].isDetached && parsed[2].displayName == "app-detached (detached)")
  }

  @Test func parsesSSHConfigHostsAndSkipsWildcards() {
    let config = """
    # Comment
    Host *
      ServerAliveInterval 60

    Host devbox build-01 *.internal !blocked
      HostName 100.64.0.5

    host gpu-mac
      User alice
    """
    #expect(SSHWorktreeCommand.parseSSHConfigHosts(config) == ["devbox", "build-01", "gpu-mac"])
  }

  @Test func storePersistsAndRemovesTargets() throws {
    let suiteName = "com.hardmax.tamok.tests.ssh.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = SSHWorktreeStore(defaults: defaults)
    let target = SSHWorktreeTarget(host: "devbox", remotePath: "~/src/app", label: "Devbox App")
    try store.add(target)
    #expect(store.targets == [target])

    let reloaded = SSHWorktreeStore(defaults: defaults)
    #expect(reloaded.targets == [target])

    reloaded.remove(id: target.id)
    #expect(reloaded.targets.isEmpty)
    #expect(SSHWorktreeStore(defaults: defaults).targets.isEmpty)
  }
}
