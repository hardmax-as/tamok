import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AgentBreadthAndLocalModelLauncherTests {
  @Test func localTitleProcessClassifiesExtendedCodingAgents() {
    let aider = LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/aider",
      arguments: ["/opt/homebrew/bin/aider", "--model", "qwen"]
    )
    #expect(aider.executable == "aider" && aider.agent == .other)

    let droid = LocalTitleProcess.classify(
      executablePath: "/usr/local/bin/droid",
      arguments: ["droid"]
    )
    #expect(droid.executable == "droid" && droid.agent == .other)

    let pythonAider = LocalTitleProcess.classify(
      executablePath: "/usr/bin/python3",
      arguments: ["python3", "/Users/dev/.local/bin/aider", "--dark-mode"]
    )
    #expect(pythonAider.executable == "aider" && pythonAider.agent == .other)

    let helpAider = LocalTitleProcess.classify(
      executablePath: "/opt/homebrew/bin/aider",
      arguments: ["aider", "--help"]
    )
    #expect(helpAider.agent == nil)
  }

  @Test func localModelLauncherBuildsLoopbackOnlyScriptsAndRejectsControlCharacters() throws {
    let ollamaScript = try #require(LocalModelLauncher.launchScript(
      provider: .ollama,
      model: "qwen2.5-coder:32b",
      target: .ollamaChat,
      ollamaExecutable: "/opt/homebrew/bin/ollama"
    ))
    #expect(ollamaScript == "exec '/opt/homebrew/bin/ollama' run 'qwen2.5-coder:32b'")

    let claudeLlama = try #require(LocalModelLauncher.launchScript(
      provider: .llamaCpp,
      model: "qwen2.5-coder.gguf",
      target: .codingAgent(executablePath: "/Users/dev/.local/bin/claude", kind: .claude)
    ))
    #expect(claudeLlama.contains("ANTHROPIC_BASE_URL='http://127.0.0.1:8081'"))
    #expect(claudeLlama.contains("'/Users/dev/.local/bin/claude' --model 'qwen2.5-coder.gguf'"))

    let aiderLM = try #require(LocalModelLauncher.launchScript(
      provider: .lmStudio,
      model: "deepseek-r1",
      target: .codingAgent(executablePath: "/opt/homebrew/bin/aider", kind: .aider)
    ))
    #expect(aiderLM.contains("OPENAI_API_BASE='http://127.0.0.1:1234/v1'"))
    #expect(aiderLM.contains("--model 'openai/deepseek-r1'"))

    #expect(LocalModelLauncher.launchScript(
      provider: .ollama,
      model: "bad\nrm -rf /",
      target: .ollamaChat
    ) == nil)
  }
}
