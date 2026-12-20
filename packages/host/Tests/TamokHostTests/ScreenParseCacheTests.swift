@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ScreenParseCacheTests {
  private let dialog = """
  Do you want to proceed?
  ❯ 1. Yes
    2. No
  """

  @Test func anUnchangedScreenIsParsedOnce() {
    var cache = ScreenParseCache()
    var parses = 0
    let parse: (String) -> ScreenDialog? = { screen in
      parses += 1
      return ScreenDialog.parse(screen)
    }
    let first = cache.dialog(for: "a", screen: dialog, parse: parse)
    #expect(first?.choices == ["Yes", "No"])
    cache.endPass()
    #expect(cache.dialog(for: "a", screen: dialog, parse: parse) == first)
    #expect(parses == 1)

    // A screen without a dialog is remembered as such.
    cache.endPass()
    #expect(cache.dialog(for: "a", screen: "idle", parse: parse) == nil)
    cache.endPass()
    #expect(cache.dialog(for: "a", screen: "idle", parse: parse) == nil)
    #expect(parses == 2)
  }

  @Test func eachSessionAndEachChangeIsParsedAgain() {
    var cache = ScreenParseCache()
    var parsed: [String] = []
    let parse: (String) -> ScreenDialog? = { screen in
      parsed.append(screen)
      return ScreenDialog.parse(screen)
    }
    _ = cache.dialog(for: "a", screen: dialog, parse: parse)
    _ = cache.dialog(for: "b", screen: dialog, parse: parse)
    cache.endPass()
    _ = cache.dialog(for: "a", screen: dialog + "\n", parse: parse)
    cache.endPass()
    // "b" was not read in the last pass, so its entry is gone.
    _ = cache.dialog(for: "b", screen: dialog, parse: parse)
    #expect(parsed == [dialog, dialog, dialog + "\n", dialog])
  }
}
