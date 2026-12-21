import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SSHTunnelTransportTests {
  @Test func buildsHardenedSSHCommandLineAndArguments() throws {
    let spec = try SSHTunnelSpec(destination: "alice@devbox.example.com", localPort: 47801, remotePort: 47800)
    #expect(spec.arguments == [
      "-N", "-T",
      "-o", "ExitOnForwardFailure=yes",
      "-o", "ServerAliveInterval=30",
      "-o", "ServerAliveCountMax=3",
      "-o", "ClearAllForwardings=yes",
      "-o", "ForwardAgent=no",
      "-o", "ForwardX11=no",
      "-L", "127.0.0.1:47801:127.0.0.1:47800",
      "--", "alice@devbox.example.com",
    ])
    #expect(
      spec.commandLine
        == "ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 "
        + "-o ClearAllForwardings=yes -o ForwardAgent=no -o ForwardX11=no "
        + "-L 127.0.0.1:47801:127.0.0.1:47800 -- alice@devbox.example.com"
    )
    #expect(spec.localBaseURL == "http://127.0.0.1:47801")
  }

  @Test func rejectsShellMetacharactersControlCharsAndOptionInjection() {
    let badDestinations = [
      "",
      "-oProxyCommand=evil",
      "alice@-host",
      "alice@host;rm -rf /",
      "alice@host$(id)",
      "alice@host`id`",
      "alice@host|cat",
      "alice@host&bg",
      "alice@host\nnext",
      "alice@host\u{1B}[31m",
      "alice@host\u{9B}2J",
      "alice@host with space",
      "a@b@c",
      "@host",
      "alice@",
      "alice@.host",
      "alice@host..com",
      String(repeating: "a", count: 254),
    ]
    for dest in badDestinations {
      #expect(throws: SSHTunnelError.self, "\(dest)") {
        _ = try SSHTunnelSpec(destination: dest)
      }
    }
  }

  @Test func rejectsNonLoopbackBindsInvalidPortsAndUnsafeIdentityPaths() {
    for bind in ["0.0.0.0", "*", "::", "192.168.1.10", "localhost"] {
      #expect(throws: SSHTunnelError.nonLoopbackBind(bind)) {
        _ = try SSHTunnelSpec(destination: "alice@box", bindAddress: bind)
      }
    }
    for port in [-1, 0, 65536, 99999] {
      #expect(throws: SSHTunnelError.self) {
        _ = try SSHTunnelSpec(destination: "alice@box", localPort: port)
      }
      #expect(throws: SSHTunnelError.self) {
        _ = try SSHTunnelSpec(destination: "alice@box", remotePort: port)
      }
      #expect(throws: SSHTunnelError.self) {
        _ = try SSHTunnelSpec(destination: "alice@box", sshPort: port)
      }
    }
    for identity in ["", "-oEvil", "/tmp/id rsa", "/tmp/key;echo", "/tmp/key\n"] {
      #expect(throws: SSHTunnelError.self) {
        _ = try SSHTunnelSpec(destination: "alice@box", identityFile: identity)
      }
    }
  }

  @Test func printModeOutputsCommandWithoutLaunchingSSH() async throws {
    let command = try TamokCommandLine.parseSSHTunnel([
      "alice@box.local", "--local-port", "47802", "--remote-port", "47800",
      "--ssh-port", "2222", "--identity", "/Users/alice/.ssh/id_ed25519", "--print",
    ])
    #expect(command.printOnly)
    var printed: [String] = []
    var launched = false
    let code = try await SSHTunnelRunner.run(
      command,
      output: { printed.append($0) },
      launch: { _, _ in
        launched = true
        return 0
      }
    )
    #expect(code == 0)
    #expect(!launched)
    #expect(printed == [
      "ssh -N -T -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 "
        + "-o ClearAllForwardings=yes -o ForwardAgent=no -o ForwardX11=no "
        + "-L 127.0.0.1:47802:127.0.0.1:47800 -p 2222 -i /Users/alice/.ssh/id_ed25519 -- alice@box.local",
    ])
  }
}
