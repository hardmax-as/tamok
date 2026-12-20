@testable import Tamok
import Testing

/// The ASCII-tinder empty state, after the reference's `HYB.ascii`. A golden drawing for the reference seed pins
/// the drawing; the structural tests say what any size and seed must look like.
@Suite(.timeLimit(.minutes(5)))
struct AsciiRangeTests {
  /// 40 × 12 at the reference seed (3.1), generated from `AsciiRange` on 2026-11-28 after the taller-peaks change
  /// (Jakob: the first port was too low and flat) and checked by eye: aurora in the upper third, peaks of different
  /// heights reaching into it, steep flanks without gaps, rock below.
  static let golden = [
    "                                        ",
    "                                     :: ",
    ":~  :     :   :~ :    :  :~ :~~ :::~::~~",
    "~~~~~~~~:^:~ ~:~:~~~ ~:::~~~:^:~~::~:: ~",
    ": ~~~  :/\\~ ~~  :·:::~::~~: ~/\\~  :   : ",
    "        / \\                ·/ \\         ",
    " ^__   /. \\     ^__         /. \\        ",
    "_  .\\  /. \\    /   \\   ^   /   \\   ^_   ",
    "..   \\ / . \\  /.. . \\ / \\  / .  \\ /  \\  ",
    "  .   \\ ...\\ /  . .. \\. .\\_      \\    \\ ",
    " . ..   .   \\..  . . ..  .   ░.    .. .\\",
    "  ..   . ░..     ...  .  .    ░... .  . ",
  ].joined(separator: "\n")

  @Test func referenceSeedMatchesTheGoldenDrawing() {
    #expect(AsciiRange(columns: 40, rows: 12).text == Self.golden)
  }

  @Test func theSameSizeAndSeedAlwaysDrawTheSame() {
    #expect(AsciiRange(columns: 54, rows: 19, seed: 7) == AsciiRange(columns: 54, rows: 19, seed: 7))
  }

  @Test func anotherSeedDrawsAnotherRange() {
    let reference = AsciiRange(columns: 54, rows: 19, seed: 3.1)
    #expect(reference.heights != AsciiRange(columns: 54, rows: 19, seed: 8.4).heights)
  }

  @Test(arguments: [(40, 12), (54, 19), (90, 30)])
  func everyColumnHasOneRidgeWithSkyAboveAndRockBelow(columns: Int, rows: Int) {
    let range = AsciiRange(columns: columns, rows: rows)
    for column in 0 ..< columns {
      let top = rows - range.heights[column]
      for row in 0 ..< rows {
        guard let cell = range.cells[row][column] else {
          continue
        }
        switch cell.kind {
        case .ridge:
          #expect(row == top, "ridge off the ridge line at \(column),\(row)")
          #expect("/\\^_".contains(cell.character))
        case .flank:
          #expect(row > top, "a flank starts under the ridge at \(column),\(row)")
          #expect("/\\|".contains(cell.character))
        case .aurora, .star:
          #expect(row < top, "sky below the ridge at \(column),\(row)")
          #expect("~:·".contains(cell.character))
        case .snow, .rock:
          #expect(row > top, "rock above the ridge at \(column),\(row)")
          #expect("*.░".contains(cell.character))
        }
      }
      #expect(range.cells[top][column]?.kind == .ridge(snowy: Double(range.heights[column]) > Double(rows) * 0.52))
    }
  }

  /// Jakob, 2026-11-28: the first port was too low and flat. The range must have tall peaks of different heights.
  @Test(arguments: [3.1, 7.0, 8.4])
  func peaksAreTallAndVaried(seed: Double) {
    let range = AsciiRange(columns: 54, rows: 20, seed: seed)
    let tallest = range.heights.max() ?? 0
    let lowest = range.heights.min() ?? 0
    #expect(Double(tallest) >= Double(range.rows) * 0.6, "the highest peak reaches well up the panel")
    #expect(tallest - lowest >= range.rows / 2, "valleys and peaks differ by at least half the height")
    let peaks = (0 ..< range.columns).filter { range.cells[range.rows - range.heights[$0]][$0]?.character == "^" }
    #expect(Set(peaks.map { range.heights[$0] }).count >= 3, "peaks of at least three different heights")
  }

  @Test func theRidgeHasNoGapsOnSteepFlanks() {
    let range = AsciiRange(columns: 90, rows: 30)
    for column in 1 ..< range.columns - 1 {
      let lower = min(range.heights[column - 1], range.heights[column + 1])
      for depth in 1 ..< max(1, range.heights[column] - lower) {
        #expect(range.cells[range.rows - range.heights[column] + depth][column]?.kind == .flank)
      }
    }
  }

  @Test func peaksAreLocalMaxima() {
    let range = AsciiRange(columns: 90, rows: 30)
    let peaks = (0 ..< range.columns).filter { range.cells[range.rows - range.heights[$0]][$0]?.character == "^" }
    #expect(peaks.isEmpty == false)
    for column in peaks {
      let height = range.heights[column]
      #expect(column == 0 || height > range.heights[column - 1])
      #expect(column == range.columns - 1 || height >= range.heights[column + 1])
    }
  }

  @Test func theAuroraIsAGreenBandInTheUpperSky() {
    let range = AsciiRange(columns: 90, rows: 30)
    let auroraRows = range.cells.enumerated().compactMap { row, line in
      line.contains {
        if case .aurora = $0?.kind {
          true
        } else {
          false
        }
      } ? row : nil
    }
    #expect(auroraRows.isEmpty == false)
    #expect(auroraRows.allSatisfy { Double($0) < Double(range.rows) * 0.45 })
  }
}
