import Foundation
@testable import Tamok
import Testing
import UIKit

/// Settings → About → Open-Source Licenses shows the generated THIRD-PARTY-NOTICES.txt from the app bundle.
@Suite(.timeLimit(.minutes(1)))
struct OpenSourceLicensesTests {
  @Test func bundledNoticesLoadFromTheAppBundle() throws {
    let url = try #require(OpenSourceLicenses.url())
    #expect(url.lastPathComponent == "THIRD-PARTY-NOTICES.txt")
    let text = try #require(OpenSourceLicenses.load())
    for marker in [
      "Apache License", "SwiftTerm", "xterm.js", "APSL", "KSCrash", "SIL OPEN FONT LICENSE", "sentry-cocoa 9.36.1",
      "Hanken Grotesk", "JetBrains Mono",
    ] {
      #expect(text.contains(marker), "missing \(marker)")
    }
  }

  @Test func aBundleWithoutNoticesLoadsNothing() {
    #expect(OpenSourceLicenses.load(from: Bundle(for: OpenSourceLicensesTestMarker.self)) == nil)
  }

  @Test func textViewIsReadOnlySelectableAndSearchable() {
    let textView = OpenSourceLicensesTextView.makeTextView(text: "MIT License\n")
    #expect(!textView.isEditable)
    #expect(textView.isSelectable)
    #expect(textView.isFindInteractionEnabled)
    #expect(textView.adjustsFontForContentSizeCategory)
    #expect(textView.text == "MIT License\n")
    #expect(textView.accessibilityLabel == "Open-source licenses")
  }
}

private final class OpenSourceLicensesTestMarker {}
