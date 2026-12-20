import Foundation

/// Money on the earnings card: Norwegian number style (`nb_NO`: space grouping, decimal comma) with
/// English labels around it. NOK reads "1 234,50 kr" and its rate "+1 250 kr/t", as Njunis and the
/// earnings card shows them; other currencies use their code.
public nonisolated enum EarningsFormat {
  public static let locale = Locale(identifier: "nb_NO")

  public static func amount(_ value: Double, currency: String, fractionDigits: Int = 0) -> String {
    let number = value.formatted(
      .number.locale(locale).precision(.fractionLength(fractionDigits)).rounded(rule: .down)
    )
    if currency == "XXX" {
      return number
    }
    return currency == "NOK" ? "\(number) kr" : "\(number) \(currency)"
  }

  public static func rate(_ value: Double, currency: String) -> String {
    let number = value.formatted(.number.locale(locale).precision(.fractionLength(0)))
    return currency == "NOK" ? "+\(number) kr/t" : "+\(number) \(currency)/h"
  }

  /// For VoiceOver: "1 234,50 kroner" reads better than "kr".
  public static func spoken(_ value: Double, currency: String, fractionDigits: Int = 0) -> String {
    let number = value.formatted(
      .number.locale(locale).precision(.fractionLength(fractionDigits)).rounded(rule: .down)
    )
    if currency == "XXX" {
      return number
    }
    return currency == "NOK" ? "\(number) kroner" : "\(number) \(currency)"
  }
}
