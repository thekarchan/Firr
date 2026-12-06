/*
Adapted from the Bitap matching core of the pre-existing fuse-swift dependency.
https://github.com/krisk/fuse-swift (1.4.0). Package APIs and dependencies are not included.

Copyright (c) 2017 Kirollos Risk <kirollos@gmail.com>

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
*/

/// Internal Swift matcher retaining the existing distance/threshold and highlight behavior.
nonisolated struct NativeFuzzyMatcher {
  struct Pattern: Sendable {
    let text: String
    let characters: [Character]
    let alphabet: [Character: UInt64]
    var length: Int { characters.count }
    var mask: UInt64 { length <= 63 ? 1 << (length - 1) : 0 }
  }
  let threshold: Double
  func createPattern(from text: String) -> Pattern? {
    let text = text.lowercased(), characters = Array(text)
    guard !characters.isEmpty else { return nil }
    var alphabet: [Character: UInt64] = [:]
    if characters.count <= 63 {
      for (index, character) in characters.enumerated() {
        alphabet[character, default: 0] |= 1 << (characters.count - index - 1)
      }
    }
    return Pattern(text: text, characters: characters, alphabet: alphabet)
  }
  func search(_ pattern: Pattern?, in string: String) -> (score: Double, ranges: [ClosedRange<Int>])? {
    guard let pattern else { return nil }
    let text = Array(string.lowercased()), count = text.count, length = pattern.length
    guard count > 0 else { return nil }
    if text == pattern.characters { return (0, [0...(count - 1)]) }
    if length > 63 { return longSearch(pattern, text: text) }
    func score(_ errors: Int, _ position: Int) -> Double { Double(errors) / Double(length) + Double(position) / 100 }
    var limit = threshold, mask = [Bool](repeating: false, count: count)
    var cursor = 0
    while cursor + length <= count {
      if text[cursor..<(cursor + length)].elementsEqual(pattern.characters) {
        limit = min(limit, score(0, cursor))
        for index in cursor..<(cursor + length) { mask[index] = true }
        cursor += length
      } else { cursor += 1 }
    }
    var previous: [UInt64] = [], maximum = length + count, best: Double?
    for errors in 0..<length {
      var low = 0, middle = maximum
      while low < middle {
        if score(errors, middle) <= limit { low = middle } else { maximum = middle }
        middle = (maximum - low) / 2 + low
      }
      maximum = middle
      let finish = min(middle, count) + length
      var bits = [UInt64](repeating: 0, count: finish + 2)
      bits[finish + 1] = (1 << errors) - 1
      if finish >= 1 {
        for offset in stride(from: finish, through: 1, by: -1) {
          let position = offset - 1
          let character = position < count ? pattern.alphabet[text[position], default: 0] : 0
          if character != 0 { mask[position] = true }
          bits[offset] = ((bits[offset + 1] << 1) | 1) & character
          if errors > 0 {
            bits[offset] |= (((previous[offset + 1] | previous[offset]) << 1) | 1) | previous[offset + 1]
          }
          if bits[offset] & pattern.mask != 0 {
            let candidate = score(errors, position)
            if candidate <= limit {
              limit = candidate
              best = candidate
              if position == 0 { break }
            }
          }
        }
      }
      if score(errors + 1, 0) > limit { break }
      previous = bits
    }
    guard let best else { return nil }
    return (best, ranges(mask))
  }
  private func ranges(_ mask: [Bool]) -> [ClosedRange<Int>] {
    var result: [ClosedRange<Int>] = [], start: Int?
    for index in mask.indices {
      if mask[index] { if start == nil { start = index } }
      else if let first = start { result.append(first...(index - 1)); start = nil }
    }
    if let start { result.append(start...(mask.count - 1)) }
    return result
  }
  /// Avoid overflowing a machine-word bit mask for long Unicode queries.
  private func longSearch(_ pattern: Pattern, text: [Character]) -> (score: Double, ranges: [ClosedRange<Int>])? {
    let length = pattern.length
    var previous = (0...text.count).map { Double($0) / 100 * Double(length) }
    for (index, character) in pattern.characters.enumerated() {
      var row = [Double](repeating: 0, count: text.count + 1)
      row[0] = Double(index + 1)
      for column in 1...text.count {
        row[column] = min(previous[column] + 1, row[column - 1] + 1,
                          previous[column - 1] + (character == text[column - 1] ? 0 : 1))
      }
      previous = row
    }
    let score = (previous.dropFirst().min() ?? Double(length)) / Double(length)
    guard score <= threshold else { return nil }
    let characters = Set(pattern.characters)
    return (score, ranges(text.map { characters.contains($0) }))
  }
}
