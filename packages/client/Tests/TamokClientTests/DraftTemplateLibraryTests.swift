import Foundation
@testable import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct DraftTemplateLibraryTests {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

  @Test func createEditAndRemoveAcrossReopens() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = DraftTemplateLibrary(directory: directory)
    let original = DraftTemplate(kind: .brief, name: "  My brief ", text: "  Check this.\n\nThen report.\n")
    try first.save(original)
    let reopened = DraftTemplateLibrary(directory: directory)
    var edit = try #require(reopened.saved.first)
    #expect(edit.id == original.id)
    #expect(edit.name == "My brief")
    #expect(edit.text == original.text)
    edit.name = "My command"
    edit.kind = .command
    edit.text = "/help"
    try reopened.save(edit)
    let last = DraftTemplateLibrary(directory: directory)
    #expect(last.saved == [edit])
    #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    try last.remove(edit)
    #expect(DraftTemplateLibrary(directory: directory).saved.isEmpty)
  }

  @Test func rejectsEmptyInputAndProtectsNamesAndBuiltIns() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DraftTemplateLibrary(directory: directory)
    let builtin = try #require(DraftTemplate.builtIns.first)
    #expect(throws: DraftTemplateLibrary.Problem.builtIn) { try library.save(builtin) }
    #expect(throws: DraftTemplateLibrary.Problem.builtIn) { try library.remove(builtin) }
    let mine = DraftTemplate(kind: .brief, name: "Mine", text: "Check")
    try library.save(mine)
    for name in ["  " + builtin.name.uppercased(), "mine"] {
      #expect(throws: DraftTemplateLibrary.Problem.duplicateName) {
        try library.save(DraftTemplate(kind: .command, name: name, text: "/help"))
      }
    }
    #expect(throws: DraftTemplateLibrary.Problem.missingName) {
      try library.save(DraftTemplate(kind: .brief, name: " \n", text: "Ready"))
    }
    #expect(throws: DraftTemplateLibrary.Problem.missingText) {
      try library.save(DraftTemplate(kind: .brief, name: "Empty", text: "\n "))
    }
    #expect(throws: DraftTemplateLibrary.Problem.missingSlash) {
      try library.save(DraftTemplate(kind: .command, name: "Command", text: "help"))
    }
    #expect(library.saved == [mine])
  }

  @Test func failedWritesKeepSavedStateAndUnreadableDataSurvivesReload() throws {
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DraftTemplateLibrary(directory: directory)
    let mine = DraftTemplate(kind: .command, name: "Check", text: "/check")
    try library.save(mine)
    let file = directory.appending(path: "templates.json")
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    #expect(throws: DraftTemplateLibrary.Problem.writeFailed) { try library.remove(mine) }
    #expect(library.saved == [mine])
    try FileManager.default.removeItem(at: file)
    let unreadable = Data([0xFF])
    try unreadable.write(to: file)
    library.reload()
    #expect(!library.canEdit)
    #expect(throws: DraftTemplateLibrary.Problem.unavailable) { try library.save(mine) }
    #expect(try Data(contentsOf: file) == unreadable)
    try Data("[]".utf8).write(to: file)
    library.reload()
    #expect(library.canEdit && library.saved.isEmpty)
  }
}
