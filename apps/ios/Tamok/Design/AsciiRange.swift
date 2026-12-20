import Foundation

/// "ASCII-tinder": a mountain range drawn in terminal characters, after the approved design reference
/// (`HYB.ascii`, round 2). Ridges are `/ \ ^ _`, steep flanks continue in `/ \`, snow `*`, rock `.` and `░`,
/// the aurora `~` and `:`, stars `·`. Ridged noise alone drew a low, flat range (design decision,
/// 2026-11-28), so the heights are now distinct peaks of their own height and width with the ridged noise as
/// detail, up to 80 % of the panel. Pure and deterministic for a size and seed (`AsciiRangeTests`);
/// `AsciiRangeView` draws it.
nonisolated struct AsciiRange: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    /// Aurora, with its band strength (0…1) for the alpha.
    case aurora(Double)
    case star
    /// The ridge line; snowy above half height.
    case ridge(snowy: Bool)
    /// A steep flank under the ridge, down to the lower neighbouring column.
    case flank
    /// Snow just under a high ridge.
    case snow
    /// Rock below the ridge, `depth` rows down.
    case rock(depth: Int)
  }

  struct Cell: Equatable, Sendable {
    let character: Character
    let kind: Kind
  }

  /// The reference's seed for the ridge noise.
  static let referenceSeed = 3.1

  let columns: Int
  let rows: Int
  /// Rows of cells, top to bottom; `nil` is empty sky or rock.
  let cells: [[Cell?]]
  /// The ridge height of each column, in rows from the bottom.
  let heights: [Int]

  init(columns: Int, rows: Int, seed: Double = Self.referenceSeed) {
    let columns = max(1, columns)
    let rows = max(1, rows)
    self.columns = columns
    self.rows = rows
    let heights = (0 ... columns).map { column in
      Self.height(column: column, columns: columns, rows: rows, seed: seed)
    }
    self.heights = Array(heights.prefix(columns))
    cells = (0 ..< rows).map { row in
      (0 ..< columns).map { column in Self.cell(row: row, column: column, rows: rows, heights: heights) }
    }
  }

  /// The drawing as text, one line per row, empty cells as spaces.
  var text: String {
    cells.map { row in String(row.map { $0?.character ?? " " }) }.joined(separator: "\n")
  }

  private static func cell(row: Int, column: Int, rows: Int, heights: [Int]) -> Cell? {
    let c = Double(column)
    let r = Double(row)
    let height = heights[column]
    let top = rows - height
    if row < top {
      let band = exp(-pow((r / Double(rows) - (0.22 + 0.06 * sin(c * 0.09))) * 9, 2))
      if band > 0.25, hash(c, r) < band {
        return Cell(character: hash(c * 3, r) > 0.5 ? "~" : ":", kind: .aurora(band))
      }
      if hash(c * 7, r * 3) > 0.992 {
        return Cell(character: "·", kind: .star)
      }
      return nil
    }
    if row == top {
      let left = column > 0 ? heights[column - 1] : height
      let right = heights[column + 1]
      let character: Character = if height > left, height >= right {
        "^"
      } else if height > left {
        "/"
      } else if height < left {
        "\\"
      } else {
        "_"
      }
      return Cell(character: character, kind: .ridge(snowy: Double(height) > Double(rows) * 0.52))
    }
    let depth = row - top
    let left = column > 0 ? heights[column - 1] : height
    let right = heights[column + 1]
    let lower = min(left, right)
    if depth < height - lower {
      // Steep flank: the slope continues down to the lower neighbour, so the ridge has no gaps.
      return Cell(character: left < right ? "/" : right < left ? "\\" : "|", kind: .flank)
    }
    if depth < 2, Double(height) > Double(rows) * 0.5 {
      return Cell(character: "*", kind: .snow)
    }
    if hash(c, r * 5) > 0.6 {
      return Cell(character: depth > 6 ? "░" : ".", kind: .rock(depth: depth))
    }
    return nil
  }

  // MARK: - Heights

  /// Peak spacing as a fraction of the width.
  static let peakSpacing = 0.16

  /// The ridge height of a column in rows: the tallest of the nearby peaks (each with its own position jitter,
  /// height and flank width from the hash), plus a little ridged noise for texture; 6…80 % of the rows.
  static func height(column: Int, columns: Int, rows: Int, seed: Double) -> Int {
    let x = Double(column) / Double(columns)
    var best = 0.0
    let first = Int((x / peakSpacing).rounded(.down)) - 2
    for index in first ..< first + 5 {
      let k = Double(index)
      let position = (k + 0.2 + 0.6 * hash(k * 1.31 + seed, seed * 0.7)) * peakSpacing
      let tall = 0.30 + 0.62 * pow(hash(k * 2.17 + seed, 4.1 + seed), 0.8)
      let width = 0.07 + 0.09 * hash(k * 3.7 + seed, 9.2)
      let distance = abs(x - position) / width
      best = max(best, tall * max(0, 1 - pow(distance, 1.15)))
    }
    let detail = ridged(x * 6, seed) - 0.45
    let fraction = min(0.8, max(0.06, 0.12 + best * 0.78 + 0.06 * detail))
    return Int((Double(rows) * fraction).rounded(.down))
  }

  // MARK: - The reference's noise, verbatim

  static func hash(_ x: Double, _ y: Double) -> Double {
    let s = sin(x * 127.1 + y * 311.7) * 43758.5453
    return s - s.rounded(.down)
  }

  static func valueNoise(_ x: Double, _ y: Double) -> Double {
    let xi = x.rounded(.down)
    let yi = y.rounded(.down)
    let xf = x - xi
    let yf = y - yi
    let u = xf * xf * (3 - 2 * xf)
    let v = yf * yf * (3 - 2 * yf)
    let a = hash(xi, yi)
    let b = hash(xi + 1, yi)
    let c = hash(xi, yi + 1)
    let d = hash(xi + 1, yi + 1)
    return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v
  }

  static func ridged(_ x: Double, _ seed: Double) -> Double {
    var sum = 0.0
    var amplitude = 0.55
    var frequency = 1.0
    for _ in 0 ..< 5 {
      let n = 1 - abs(valueNoise(x * frequency + seed, seed * 1.7) * 2 - 1)
      sum += amplitude * n * n
      frequency *= 2.07
      amplitude *= 0.48
    }
    return sum
  }
}
