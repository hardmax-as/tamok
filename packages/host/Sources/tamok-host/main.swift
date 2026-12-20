import Foundation
import TamokHost

PlatformProcess.ignoreSigpipe()
PlatformProcess.raiseOpenFileLimit()

let arguments = Array(CommandLine.arguments.dropFirst())
switch URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent {
case "rosta": await exit(RostaCommandLine.run(arguments))
case "tamok": await exit(TamokCLI.run(arguments))
default: break
}
// Before any other thread exists: the allocator already read its LaunchAgent settings, and nothing the host starts
// (shells, agents, git) inherits them.
HostMemoryTrim.removeHostOnlyAllocatorVariables()

await exit(TamokCommandLine.run(arguments))
