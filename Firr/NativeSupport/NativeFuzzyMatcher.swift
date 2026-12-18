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
    let characters: [Character]
    let alphabet: [Character: UInt64]
    let isASCII: Bool
    let nonASCIICount: Int
    let asciiBytes: [UInt8]
    let asciiAlphabet: [UInt64]
    let asciiUniqueCounts: [(byte: UInt8, count: Int)]
    let unicodeUniqueCounts: [(character: Character, count: Int)]
    let longSymbols: [Character: Int]
    let longQuery: [Int]
    let longASCIISymbols: [Int]
    var length: Int { characters.count }
    var mask: UInt64 { length <= 63 ? 1 << (length - 1) : 0 }
  }
  let threshold: Double

  func createPattern(from text: String) -> Pattern? {
    let lowered = text.lowercased()
    let characters = Array(lowered)
    guard !characters.isEmpty else { return nil }
    let isASCII = lowered.utf8.allSatisfy { $0 < 128 }
    var nonASCIICount = 0
    var asciiBytes: [UInt8] = []
    var asciiAlphabet: [UInt64] = []
    var asciiUniqueCounts: [(byte: UInt8, count: Int)] = []
    var unicodeUniqueCounts: [(character: Character, count: Int)] = []
    var alphabet: [Character: UInt64] = [:]

    if isASCII {
      asciiBytes = Array(lowered.utf8)
      var counts = [Int](repeating: 0, count: 128)
      for b in asciiBytes { counts[Int(b)] += 1 }
      asciiUniqueCounts.reserveCapacity(16)
      for b in 0..<128 where counts[b] > 0 {
        asciiUniqueCounts.append((UInt8(b), counts[b]))
      }
      if asciiBytes.count <= 63 {
        asciiAlphabet = [UInt64](repeating: 0, count: 128)
        let n = asciiBytes.count
        for index in 0..<n {
          asciiAlphabet[Int(asciiBytes[index])] |= 1 << (n - index - 1)
        }
      }
    } else {
      for ch in characters where !ch.isASCII {
        nonASCIICount += 1
      }
    }

    if characters.count <= 63 {
      let n = characters.count
      alphabet.reserveCapacity(n)
      var charCounts: [Character: Int] = [:]
      charCounts.reserveCapacity(n)
      for (index, character) in characters.enumerated() {
        alphabet[character, default: 0] |= 1 << (n - index - 1)
        charCounts[character, default: 0] += 1
      }
      unicodeUniqueCounts = charCounts.map { ($0.key, $0.value) }
    }

    var longSymbols: [Character: Int] = [:]
    var longQuery: [Int] = []
    var longASCIISymbols: [Int] = []
    if characters.count > 63 {
      longQuery.reserveCapacity(characters.count)
      for character in characters {
        if let symbol = longSymbols[character] {
          longQuery.append(symbol)
        } else {
          let symbol = longSymbols.count + 1
          longSymbols[character] = symbol
          longQuery.append(symbol)
        }
      }
      if isASCII {
        longASCIISymbols = [Int](repeating: 0, count: 128)
        for (ch, sym) in longSymbols {
          if let b = ch.asciiValue { longASCIISymbols[Int(b)] = sym }
        }
      }
    }

    return Pattern(
      characters: characters,
      alphabet: alphabet,
      isASCII: isASCII,
      nonASCIICount: nonASCIICount,
      asciiBytes: asciiBytes,
      asciiAlphabet: asciiAlphabet,
      asciiUniqueCounts: asciiUniqueCounts,
      unicodeUniqueCounts: unicodeUniqueCounts,
      longSymbols: longSymbols,
      longQuery: longQuery,
      longASCIISymbols: longASCIISymbols
    )
  }

  @inline(__always)
  private static func asciiLower(_ b: UInt8) -> UInt8 {
    (b >= 65 && b <= 90) ? (b | 32) : b
  }

  @inline(__always)
  private static func isAllASCII(_ buf: UnsafeBufferPointer<UInt8>) -> Bool {
    guard let base = buf.baseAddress else { return true }
    let count = buf.count
    var i = 0
    while i + 8 <= count {
      let word = UnsafeRawPointer(base + i).loadUnaligned(as: UInt64.self)
      if word & 0x8080_8080_8080_8080 != 0 { return false }
      i += 8
    }
    while i < count {
      if base[i] >= 128 { return false }
      i += 1
    }
    return true
  }

  func search(_ pattern: Pattern?, in string: String) -> (score: Double, ranges: [ClosedRange<Int>])? {
    guard let pattern else { return nil }
    var string = string
    let fastResult: ((score: Double, ranges: [ClosedRange<Int>])?, handled: Bool) =
      string.withUTF8 { buf in
        guard !buf.isEmpty else { return (nil, true) }
        guard Self.isAllASCII(buf) else { return (nil, false) }
        if !pattern.isASCII {
          if Double(pattern.nonASCIICount) / Double(pattern.length) > threshold {
            return (nil, true)
          }
          return (nil, false)
        }
        return (searchASCIIBuffer(pattern, buf: buf), true)
      }
    if fastResult.handled { return fastResult.0 }

    let text = Array(string.lowercased())
    let count = text.count
    let length = pattern.length
    guard count > 0 else { return nil }
    if text == pattern.characters { return (0, [0...(count - 1)]) }
    if length > 63 { return longSearchUnicode(pattern, text: text) }
    return bitapUnicode(pattern, text: text)
  }

  private func searchASCIIBuffer(
    _ pattern: Pattern,
    buf: UnsafeBufferPointer<UInt8>
  ) -> (score: Double, ranges: [ClosedRange<Int>])? {
    let count = buf.count
    let length = pattern.length
    let maxPos = max(0, Int((threshold * 100.0).rounded(.down)))
    let maxErrors = Int((threshold * Double(length)).rounded(.down))

    if length > 63 {
      return longSearchASCIIBuffer(pattern, buf: buf, maxPos: maxPos, maxErrors: maxErrors)
    }

    let windowEnd = min(count, maxPos + length)
    return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: windowEnd) { winBuf in
      var loMask: UInt64 = 0
      var hiMask: UInt64 = 0
      for i in 0..<windowEnd {
        let lb = Self.asciiLower(buf[i])
        winBuf[i] = lb
        if lb < 64 { loMask |= (1 << lb) } else { hiMask |= (1 << (lb - 64)) }
      }

      if count == length {
        var equal = true
        for i in 0..<length {
          if winBuf[i] != pattern.asciiBytes[i] { equal = false; break }
        }
        if equal { return (0, [0...(count - 1)]) }
      }

      var missing = 0
      for entry in pattern.asciiUniqueCounts {
        let b = entry.byte
        let present = b < 64 ? ((loMask & (1 << b)) != 0) : ((hiMask & (1 << (b - 64))) != 0)
        if !present {
          missing += entry.count
          if missing > maxErrors { return nil }
        }
      }

      let invLength = 1.0 / Double(length)
      @inline(__always) func score(_ errors: Int, _ position: Int) -> Double {
        Double(errors) * invLength + Double(position) * 0.01
      }

      var limit = threshold
      let pat = pattern.asciiBytes
      var cursor = 0
      var exactEnd = 0
      while cursor + length <= windowEnd {
        var eq = true
        for j in 0..<length {
          if winBuf[cursor + j] != pat[j] { eq = false; break }
        }
        if eq {
          limit = min(limit, score(0, cursor))
          cursor += length
          exactEnd = cursor
        } else {
          cursor += 1
        }
      }

      let maxFinish = min(maxPos, count) + length
      let bufLen = maxFinish + 2
      var best: Double?
      var maxVisited = 0
      let patMask = pattern.mask

      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: bufLen) { prevBuf in
        withUnsafeTemporaryAllocation(of: UInt64.self, capacity: bufLen) { bitsBuf in
          prevBuf.initialize(repeating: 0)
          bitsBuf.initialize(repeating: 0)
          var previous = prevBuf
          var bits = bitsBuf
          var maximum = length + count

          pattern.asciiAlphabet.withUnsafeBufferPointer { alphaBuf in
            for errors in 0..<length {
              var low = 0, middle = maximum
              while low < middle {
                if score(errors, middle) <= limit { low = middle } else { maximum = middle }
                middle = (maximum - low) / 2 + low
              }
              maximum = middle
              let finish = min(middle, count) + length
              if finish > maxVisited { maxVisited = finish }
              for k in 0...(finish + 1) { bits[k] = 0 }
              bits[finish + 1] = (1 << errors) - 1
              if finish >= 1 {
                if errors == 0 {
                  for offset in stride(from: finish, through: 1, by: -1) {
                    let position = offset - 1
                    let character = position < windowEnd ? alphaBuf[Int(winBuf[position])] : 0
                    let val = ((bits[offset + 1] << 1) | 1) & character
                    bits[offset] = val
                    if val & patMask != 0 {
                      let candidate = score(0, position)
                      if candidate <= limit {
                        limit = candidate
                        best = candidate
                        if position == 0 { break }
                      }
                    }
                  }
                } else {
                  for offset in stride(from: finish, through: 1, by: -1) {
                    let position = offset - 1
                    let character = position < windowEnd ? alphaBuf[Int(winBuf[position])] : 0
                    let prevNext = previous[offset + 1]
                    let val = (((bits[offset + 1] << 1) | 1) & character)
                      | (((prevNext | previous[offset]) << 1) | 1)
                      | prevNext
                    bits[offset] = val
                    if val & patMask != 0 {
                      let candidate = score(errors, position)
                      if candidate <= limit {
                        limit = candidate
                        best = candidate
                        if position == 0 { break }
                      }
                    }
                  }
                }
              }
              if score(errors + 1, 0) > limit { break }
              swap(&previous, &bits)
            }
          }
        }
      }

      guard let best else { return nil }

      // Compute highlight ranges only on a confirmed match.
      return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: count) { mask in
        mask.initialize(repeating: 0)
        let alpha = pattern.asciiAlphabet
        let visitedEnd = min(count, maxVisited)
        for p in 0..<visitedEnd {
          if alpha[Int(winBuf[p])] != 0 { mask[p] = 1 }
        }
        // Mark exact matches across the full string (matches original Bitap mask semantics).
        var c = 0
        if exactEnd > 0 || count > windowEnd {
          while c + length <= count {
            var eq = true
            for j in 0..<length {
              let b = c + j < windowEnd ? winBuf[c + j] : Self.asciiLower(buf[c + j])
              if b != pat[j] { eq = false; break }
            }
            if eq {
              for j in c..<(c + length) { mask[j] = 1 }
              c += length
            } else {
              c += 1
            }
          }
        }
        return (best, coalesceRanges(count: count) { mask[$0] != 0 })
      }
    }
  }

  private func longSearchASCIIBuffer(
    _ pattern: Pattern,
    buf: UnsafeBufferPointer<UInt8>,
    maxPos: Int,
    maxErrors: Int
  ) -> (score: Double, ranges: [ClosedRange<Int>])? {
    let count = buf.count
    let length = pattern.length
    let denominator = Double(length)
    let maxCost = threshold * denominator
    guard Double(max(0, length - count)) <= maxCost else { return nil }

    if count == length {
      var eq = true
      for i in 0..<length {
        if Self.asciiLower(buf[i]) != pattern.asciiBytes[i] { eq = false; break }
      }
      if eq { return (0, [0...(count - 1)]) }
    }

    let windowEnd = min(count, maxPos + length + maxErrors)
    let symTable = pattern.longASCIISymbols
    return withUnsafeTemporaryAllocation(of: Int.self, capacity: windowEnd) { inBuf -> (score: Double, ranges: [ClosedRange<Int>])? in
      var loMask: UInt64 = 0
      var hiMask: UInt64 = 0
      for i in 0..<windowEnd {
        let lb = Self.asciiLower(buf[i])
        if lb < 64 { loMask |= (1 << lb) } else { hiMask |= (1 << (lb - 64)) }
        inBuf[i] = symTable[Int(lb)]
      }

      var missing = 0
      for entry in pattern.asciiUniqueCounts {
        let b = entry.byte
        let present = b < 64 ? ((loMask & (1 << b)) != 0) : ((hiMask & (1 << (b - 64))) != 0)
        if !present {
          missing += entry.count
          if missing > maxErrors { return nil }
        }
      }

      let cols = windowEnd + 1
      let scale = denominator * 0.01
      var bestVal = denominator + 1.0

      withUnsafeTemporaryAllocation(of: Double.self, capacity: cols) { prevBuf in
        withUnsafeTemporaryAllocation(of: Double.self, capacity: cols) { rowBuf in
          var previous = prevBuf
          var row = rowBuf
          for c in 0...windowEnd { previous[c] = Double(c) * scale }
          let query = pattern.longQuery

          for index in 0..<length {
            let symbol = query[index]
            row[0] = Double(index + 1)
            var rowMin = row[0]
            for column in 1...windowEnd {
              let sub = previous[column - 1] + (symbol == inBuf[column - 1] ? 0.0 : 1.0)
              let del = previous[column] + 1.0
              let ins = row[column - 1] + 1.0
              let val = min(del, min(ins, sub))
              row[column] = val
              if val < rowMin { rowMin = val }
            }
            if rowMin > maxCost { return }
            swap(&previous, &row)
          }

          bestVal = denominator
          for c in 1...windowEnd {
            if previous[c] < bestVal { bestVal = previous[c] }
          }
        }
      }

      let score = bestVal / denominator
      guard score <= threshold else { return nil }

      return (score, coalesceRanges(count: count) { symTable[Int(Self.asciiLower(buf[$0]))] != 0 })
    }
  }

  @inline(__always)
  private func coalesceRanges(count: Int, isMatched: (Int) -> Bool) -> [ClosedRange<Int>] {
    var result: [ClosedRange<Int>] = [], start: Int?
    for index in 0..<count {
      if isMatched(index) {
        if start == nil { start = index }
      } else if let first = start {
        result.append(first...(index - 1))
        start = nil
      }
    }
    if let start { result.append(start...(count - 1)) }
    return result
  }

  private func bitapUnicode(_ pattern: Pattern, text: [Character]) -> (score: Double, ranges: [ClosedRange<Int>])? {
    let count = text.count, length = pattern.length
    let maxPos = max(0, Int((threshold * 100.0).rounded(.down)))
    let maxErrors = Int((threshold * Double(length)).rounded(.down))
    let windowEnd = min(count, maxPos + length)

    var present = Set<Character>(minimumCapacity: min(windowEnd, 64))
    for i in 0..<windowEnd { present.insert(text[i]) }
    var missing = 0
    for entry in pattern.unicodeUniqueCounts where !present.contains(entry.character) {
      missing += entry.count
      if missing > maxErrors { return nil }
    }

    func score(_ errors: Int, _ position: Int) -> Double { Double(errors) / Double(length) + Double(position) / 100 }
    var limit = threshold
    var cursor = 0
    let exactLimit = min(count, windowEnd)
    while cursor + length <= exactLimit {
      if text[cursor..<(cursor + length)].elementsEqual(pattern.characters) {
        limit = min(limit, score(0, cursor))
        cursor += length
      } else { cursor += 1 }
    }

    let maxBuf = windowEnd + length + 2
    var best: Double?
    var maximum = length + count
    withUnsafeTemporaryAllocation(of: UInt64.self, capacity: maxBuf) { bufA in
      withUnsafeTemporaryAllocation(of: UInt64.self, capacity: maxBuf) { bufB in
        var previous = bufA
        var bits = bufB
        for errors in 0..<length {
          var low = 0, middle = maximum
          while low < middle {
            if score(errors, middle) <= limit { low = middle } else { maximum = middle }
            middle = (maximum - low) / 2 + low
          }
          maximum = middle
          let finish = min(middle, count) + length
          bits[finish + 1] = (1 << errors) - 1
          if finish >= 1 {
            for offset in stride(from: finish, through: 1, by: -1) {
              let position = offset - 1
              let character = position < count ? pattern.alphabet[text[position], default: 0] : 0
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
          swap(&previous, &bits)
        }
      }
    }
    guard let best else { return nil }
    var mask = [Bool](repeating: false, count: count)
    for i in 0..<windowEnd where pattern.alphabet[text[i]] != nil { mask[i] = true }
    if count > windowEnd {
      var c = max(0, windowEnd - length + 1)
      while c + length <= count {
        if text[c..<(c + length)].elementsEqual(pattern.characters) {
          for j in c..<(c + length) { mask[j] = true }
          c += length
        } else { c += 1 }
      }
    }
    return (best, coalesceRanges(count: count) { mask[$0] })
  }

  /// Avoid overflowing a machine-word bit mask for long Unicode queries.
  private func longSearchUnicode(_ pattern: Pattern, text: [Character]) -> (score: Double, ranges: [ClosedRange<Int>])? {
    let length = pattern.length
    let denominator = Double(length)
    guard Double(max(0, length - text.count)) / denominator <= threshold else { return nil }
    let symbols = pattern.longSymbols
    let query = pattern.longQuery
    let input = text.map { symbols[$0, default: 0] }
    let present = Set(input)
    let missing = query.count { !present.contains($0) }
    guard Double(missing) / denominator <= threshold else { return nil }
    var previous = (0...text.count).map { Double($0) / 100 * Double(length) }
    var row = [Double](repeating: 0, count: previous.count)
    for (index, symbol) in query.enumerated() {
      row[0] = Double(index + 1)
      for column in 1...text.count {
        row[column] = min(previous[column] + 1, row[column - 1] + 1,
                          previous[column - 1] + (symbol == input[column - 1] ? 0 : 1))
      }
      swap(&previous, &row)
    }
    let score = (previous.dropFirst().min() ?? denominator) / denominator
    guard score <= threshold else { return nil }
    return (score, coalesceRanges(count: input.count) { input[$0] != 0 })
  }
}
