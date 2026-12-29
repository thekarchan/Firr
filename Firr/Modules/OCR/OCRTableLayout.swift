import Foundation
import CoreGraphics
import os

nonisolated struct OCRRecognizedContent: Codable, Sendable, Equatable {
  let text: String
  var html: String? = nil
}

nonisolated struct OCRTableCell: Sendable, Equatable {
  let text: String
  let rowRange: ClosedRange<Int>
  let columnRange: ClosedRange<Int>
}

nonisolated struct OCRTableBlock: Sendable, Equatable {
  let boundingBox: CGRect
  let rowCount: Int
  let columnCount: Int
  let cells: [OCRTableCell]

  var nonEmptyCellCount: Int {
    cells.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
  }
}

nonisolated enum OCRDocumentElement: Sendable, Equatable {
  case table(OCRTableBlock)
  case paragraph(text: String, boundingBox: CGRect)

  var isTable: Bool {
    if case .table = self { return true }
    return false
  }

  var boundingBox: CGRect {
    switch self {
    case .table(let block): block.boundingBox
    case .paragraph(_, let box): box
    }
  }
}

/// Session-scoped HTML cache keyed by image asset fingerprint so merged-cell
/// structure (`rowspan` / `colspan`) survives cached history copies without a schema migration.
nonisolated enum OCRTableHTMLCache {
  private struct Entry: Sendable {
    let fingerprint: String
    let html: String
  }
  private static let capacity = 64
  private static let entries = OSAllocatedUnfairLock(initialState: [Entry]())

  static func store(_ html: String?, for fingerprint: String) {
    guard !fingerprint.isEmpty else { return }
    entries.withLock { list in
      list.removeAll { $0.fingerprint == fingerprint }
      guard let html, !html.isEmpty else { return }
      if list.count >= capacity { list.removeFirst(list.count - capacity + 1) }
      list.append(Entry(fingerprint: fingerprint, html: html))
    }
  }

  static func html(for fingerprint: String?) -> String? {
    guard let fingerprint, !fingerprint.isEmpty else { return nil }
    return entries.withLock { list in
      list.last(where: { $0.fingerprint == fingerprint })?.html
    }
  }

  static func clear() {
    entries.withLock { $0.removeAll() }
  }
}

/// Reconstructs single and multi-table 2D layouts (stacked, side-by-side, dashboard
/// grids, merged cells, and empty cells) into spreadsheet-compatible TSV and HTML.
nonisolated enum OCRTableLayout {
  struct ObservationLine: Sendable {
    var text: String
    var box: CGRect
  }

  private struct RowCluster: Sendable {
    var items: [ObservationLine]

    var minY: CGFloat { items.map(\.box.minY).min() ?? 0 }
    var maxY: CGFloat { items.map(\.box.maxY).max() ?? 0 }
    var midY: CGFloat { (minY + maxY) * 0.5 }
    var height: CGFloat { max(0.001, maxY - minY) }
    var minX: CGFloat { items.map(\.box.minX).min() ?? 0 }
    var maxX: CGFloat { items.map(\.box.maxX).max() ?? 0 }
    var boundingBox: CGRect {
      CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }
  }

  private struct ColumnTrack: Sendable {
    var minX: CGFloat
    var maxX: CGFloat
    var leftAnchors: [CGFloat]
    var rightAnchors: [CGFloat]
    var centerAnchors: [CGFloat]
    var occupiedRows: Set<Int>

    var width: CGFloat { max(0.001, maxX - minX) }
    var medianLeft: CGFloat { OCRTableLayout.median(leftAnchors) }
    var medianRight: CGFloat { OCRTableLayout.median(rightAnchors) }
    var medianCenter: CGFloat { OCRTableLayout.median(centerAnchors) }
  }

  // MARK: - Fast Precheck

  /// Fast geometric precheck for whether observations contain horizontally separated columns.
  static func mayContainMultiColumnTable(lines rawLines: [(text: String, box: CGRect)]) -> Bool {
    let cleaned = cleanObservations(rawLines)
    guard cleaned.count >= 3 else { return false }
    let rows = clusterRows(cleaned, mergeCloseWords: true)
    let multiRows = rows.filter { $0.items.count >= 2 }
    if multiRows.count >= 2 { return true }
    // Also catch staggered 2-column or merged-cell tables where different rows occupy distinct X bands.
    guard rows.count >= 2, multiRows.count >= 1 else { return false }
    let multi = multiRows[0]
    let separatedSingle = rows.contains { row in
      guard row.items.count == 1 else { return false }
      let box = row.items[0].box
      return multi.items.contains { abs(box.minX - $0.box.minX) < 0.04 || abs(box.maxX - $0.box.maxX) < 0.04 }
    }
    return separatedSingle
  }

  // MARK: - Merging Vision Document Tables + Geometric Multi-Table Fallback

  static func mergeDocumentAndGeometric(
    documentTables rawTables: [OCRTableBlock],
    lines rawLines: [(text: String, box: CGRect)]
  ) -> [OCRDocumentElement] {
    let hasPrimaryMultiRowTable = rawTables.contains { $0.rowCount >= 2 && $0.columnCount >= 2 && $0.nonEmptyCellCount >= 2 }
    let validTables = rawTables.filter { table in
      guard table.columnCount >= 2, table.nonEmptyCellCount >= 2 else { return false }
      if table.rowCount >= 2 { return true }
      // Allow a 1-row summary strip only when paired with another multi-row table.
      return hasPrimaryMultiRowTable && rawTables.count >= 2
    }

    let remainingLines = rawLines.filter { line in
      let center = CGPoint(x: line.box.midX, y: line.box.midY)
      return !validTables.contains { table in
        let expanded = table.boundingBox.insetBy(dx: -0.006, dy: -0.006)
        if expanded.contains(center) { return true }
        let intersection = expanded.intersection(line.box)
        guard !intersection.isNull else { return false }
        let lineArea = max(1e-6, line.box.width * line.box.height)
        return (intersection.width * intersection.height) / lineArea >= 0.55
      }
    }

    var elements: [OCRDocumentElement] = validTables.map { .table($0) }
    elements.append(contentsOf: extractGeometricElements(from: remainingLines))
    return elements
  }

  // MARK: - Geometric 2D Multi-Table Reconstruction

  static func extractGeometricElements(from rawLines: [(text: String, box: CGRect)]) -> [OCRDocumentElement] {
    let cleaned = cleanObservations(rawLines)
    guard !cleaned.isEmpty else { return [] }
    return partitionRegion(cleaned, depth: 0)
  }

  private static func cleanObservations(_ rawLines: [(text: String, box: CGRect)]) -> [ObservationLine] {
    rawLines.compactMap { entry in
      let trimmed = entry.text
        .split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
      guard !trimmed.isEmpty,
            entry.box.width.isFinite, entry.box.height.isFinite,
            entry.box.minX.isFinite, entry.box.minY.isFinite,
            entry.box.width > 0, entry.box.height > 0 else { return nil }
      return ObservationLine(text: trimmed, box: entry.box)
    }
  }

  /// Recursive 2D XY-Cut partitioning so side-by-side tables (including ones with
  /// different row heights/counts) and vertically stacked tables are isolated cleanly.
  private static func partitionRegion(_ items: [ObservationLine], depth: Int) -> [OCRDocumentElement] {
    guard items.count >= 3, depth < 6 else {
      return paragraphsFromLeaf(items)
    }

    // 1. Horizontal Y-Cut: split vertically separated bands where no box crosses the Y gap.
    if let ySlices = splitHorizontallyByYGap(items), ySlices.count > 1 {
      return ySlices.flatMap { partitionRegion($0, depth: depth + 1) }
    }

    // 2. Vertical X-Cut: split side-by-side tables separated by a clear vertical gutter.
    if let xSlices = splitVerticallyByXGutter(items), xSlices.count > 1 {
      return xSlices.flatMap { partitionRegion($0, depth: depth + 1) }
    }

    // 3. Leaf region: cluster rows, split sub-blocks (headings, pitch jumps, column-grid shifts), and classify.
    return analyzeLeafRegion(items)
  }

  private static func splitHorizontallyByYGap(_ items: [ObservationLine]) -> [[ObservationLine]]? {
    guard items.count >= 4 else { return nil }
    let medianHeight = median(items.map(\.box.height))
    // Sort top-to-bottom (maxY descending).
    let sorted = items.sorted { $0.box.maxY > $1.box.maxY }

    // Sweep top-to-bottom tracking the lowest minY seen so far to find clean Y-projection gaps.
    var gaps: [(index: Int, gap: CGFloat)] = []
    var runningMinY = sorted[0].box.minY
    for i in 0..<(sorted.count - 1) {
      runningMinY = min(runningMinY, sorted[i].box.minY)
      let nextMaxY = sorted[i + 1].box.maxY
      let gap = runningMinY - nextMaxY
      if gap > 0 {
        gaps.append((i, gap))
      }
    }
    if gaps.count == 1 {
      let only = gaps[0]
      guard only.gap >= medianHeight * 2.5 else { return nil }
      let topSlice = Array(sorted[0...only.index])
      let bottomSlice = Array(sorted[(only.index + 1)...])
      let topSpan = (topSlice.map(\.box.maxY).max() ?? 0) - (topSlice.map(\.box.minY).min() ?? 0)
      let bottomSpan = (bottomSlice.map(\.box.maxY).max() ?? 0) - (bottomSlice.map(\.box.minY).min() ?? 0)
      guard topSpan >= medianHeight * 2.2, bottomSpan >= medianHeight * 2.2 else { return nil }
      return [topSlice, bottomSlice]
    }
    guard gaps.count >= 2 else { return nil }

    // Estimate typical inter-row whitespace gap from the lower half of positive gaps.
    let sortedGapValues = gaps.map(\.gap).sorted()
    let lowerHalf = Array(sortedGapValues.prefix(max(1, (sortedGapValues.count + 1) / 2)))
    let typicalGap = median(lowerHalf)
    let splitThreshold = max(medianHeight * 1.45, typicalGap * 2.1 + medianHeight * 0.35)

    var cutIndices: [Int] = []
    for candidate in gaps where candidate.gap >= splitThreshold {
      cutIndices.append(candidate.index)
    }
    guard !cutIndices.isEmpty else { return nil }

    var slices: [[ObservationLine]] = []
    var start = 0
    for cut in cutIndices {
      slices.append(Array(sorted[start...cut]))
      start = cut + 1
    }
    if start < sorted.count {
      slices.append(Array(sorted[start...]))
    }
    return slices.count > 1 ? slices : nil
  }

  private static func splitVerticallyByXGutter(_ items: [ObservationLine]) -> [[ObservationLine]]? {
    guard items.count >= 6 else { return nil }
    let medianHeight = median(items.map(\.box.height))
    let sorted = items.sorted { $0.box.minX < $1.box.minX }

    var gutters: [(index: Int, leftMaxX: CGFloat, rightMinX: CGFloat, width: CGFloat)] = []
    var runningMaxX = sorted[0].box.maxX
    for i in 0..<(sorted.count - 1) {
      runningMaxX = max(runningMaxX, sorted[i].box.maxX)
      let nextMinX = sorted[i + 1].box.minX
      let width = nextMinX - runningMaxX
      if width >= max(0.055, medianHeight * 1.4) {
        gutters.append((i, runningMaxX, nextMinX, width))
      }
    }
    guard !gutters.isEmpty else { return nil }

    // Evaluate candidate gutters widest-first; cut only when both sides are genuinely independent blocks.
    for gutter in gutters.sorted(by: { $0.width > $1.width }) {
      let leftItems = Array(sorted[0...gutter.index])
      let rightItems = Array(sorted[(gutter.index + 1)...])
      guard leftItems.count >= 3, rightItems.count >= 3 else { continue }

      let leftRows = clusterRows(leftItems, mergeCloseWords: true)
      let rightRows = clusterRows(rightItems, mergeCloseWords: true)
      guard leftRows.count >= 2, rightRows.count >= 2 else { continue }

      let leftMulti = leftRows.filter { $0.items.count >= 2 }.count >= 2
      let rightMulti = rightRows.filter { $0.items.count >= 2 }.count >= 2

      // Criterion A: Row Y-rhythms do not align across the gutter (e.g. 4-row table next to 3-row table).
      let yTolerance = max(medianHeight * 0.55, 0.018)
      let unmatchedLeft = leftRows.filter { lr in !rightRows.contains { abs($0.midY - lr.midY) <= yTolerance } }.count
      let unmatchedRight = rightRows.filter { rr in !leftRows.contains { abs($0.midY - rr.midY) <= yTolerance } }.count
      let totalRows = leftRows.count + rightRows.count
      let rhythmMismatch = (leftMulti || rightMulti) &&
        (leftRows.count != rightRows.count || unmatchedLeft + unmatchedRight >= max(2, totalRows / 3)) &&
        (unmatchedLeft + unmatchedRight >= 2)

      // Criterion B: Both sides are multi-column tables on their own, and the gutter between them
      // is substantially wider than each side's internal column spacing.
      var wideTableGutter = false
      if leftMulti && rightMulti {
        let leftGap = typicalInternalColumnGap(in: leftRows)
        let rightGap = typicalInternalColumnGap(in: rightRows)
        let refGap = max(leftGap, rightGap)
        if refGap > 0 && gutter.width >= max(0.08, refGap * 2.15) {
          wideTableGutter = true
        }
      }

      if rhythmMismatch || wideTableGutter {
        return [leftItems, rightItems]
      }
    }
    return nil
  }

  private static func typicalInternalColumnGap(in rows: [RowCluster]) -> CGFloat {
    var gaps: [CGFloat] = []
    for row in rows where row.items.count >= 2 {
      for i in 0..<(row.items.count - 1) {
        let gap = row.items[i + 1].box.minX - row.items[i].box.maxX
        if gap > 0 { gaps.append(gap) }
      }
    }
    return gaps.isEmpty ? 0 : median(gaps)
  }

  private static func clusterRows(_ items: [ObservationLine], mergeCloseWords: Bool) -> [RowCluster] {
    guard !items.isEmpty else { return [] }
    let medianHeight = median(items.map(\.box.height))
    let sorted = items.sorted {
      abs($0.box.midY - $1.box.midY) > medianHeight * 0.35
        ? $0.box.midY > $1.box.midY
        : $0.box.minX < $1.box.minX
    }

    var rows: [RowCluster] = []
    for item in sorted {
      var bestRowIndex: Int?
      var bestScore: CGFloat = -.infinity
      for (index, row) in rows.enumerated() {
        let overlapY = min(item.box.maxY, row.maxY) - max(item.box.minY, row.minY)
        let minH = max(0.001, min(item.box.height, row.height))
        let overlapRatio = overlapY / minH
        let centerDiff = abs(item.box.midY - row.midY)
        let sameVerticalBand = overlapRatio >= 0.32 || centerDiff <= max(medianHeight, row.height) * 0.45
        guard sameVerticalBand else { continue }

        // Do not collapse vertically stacked lines within the same column into one horizontal row item list
        // unless they substantially overlap on the exact same baseline.
        let overlapsHorizontally = row.items.contains { existing in
          let overlapX = min(item.box.maxX, existing.box.maxX) - max(item.box.minX, existing.box.minX)
          return overlapX > min(item.box.width, existing.box.width) * 0.35
        }
        if overlapsHorizontally && overlapRatio < 0.65 {
          continue
        }
        let score = overlapRatio - centerDiff
        if score > bestScore {
          bestScore = score
          bestRowIndex = index
        }
      }
      if let idx = bestRowIndex {
        rows[idx].items.append(item)
      } else {
        rows.append(RowCluster(items: [item]))
      }
    }

    rows.sort { $0.midY > $1.midY }
    for idx in rows.indices {
      rows[idx].items.sort { $0.box.minX < $1.box.minX }
    }

    if mergeCloseWords {
      mergeIntraCellFragments(in: &rows, medianHeight: medianHeight)
    }
    return rows
  }

  /// Merges adjacent words within the same cell (e.g. "LOCAL" + "4827") while never merging
  /// across an X-gap where other rows in the block establish a real column boundary.
  private static func mergeIntraCellFragments(in rows: inout [RowCluster], medianHeight: CGFloat) {
    let baseWordGap = max(0.012, medianHeight * 0.55)
    for r in rows.indices where rows[r].items.count >= 2 {
      var merged: [ObservationLine] = [rows[r].items[0]]
      for idx in 1..<rows[r].items.count {
        let prev = merged[merged.count - 1]
        let curr = rows[r].items[idx]
        let gap = curr.box.minX - prev.box.maxX

        var shouldMerge = false
        if gap <= baseWordGap {
          // Verify that at least two other rows don't maintain separate columns right across this split.
          let splitLeft = prev.box.maxX
          let splitRight = curr.box.minX
          let confirmingSplitRows = rows.indices.filter { otherIdx in
            guard otherIdx != r, rows[otherIdx].items.count >= 2 else { return false }
            let hasLeft = rows[otherIdx].items.contains {
              $0.box.maxX <= splitRight + 0.008 && abs($0.box.minX - prev.box.minX) <= 0.03
            }
            let hasRight = rows[otherIdx].items.contains {
              $0.box.minX >= splitLeft - 0.008 && abs($0.box.minX - curr.box.minX) <= 0.03
            }
            return hasLeft && hasRight
          }.count
          shouldMerge = confirmingSplitRows == 0
        }

        if shouldMerge {
          let joiner = needsSpaceBetween(prev.text, curr.text) ? " " : ""
          merged[merged.count - 1] = ObservationLine(
            text: prev.text + joiner + curr.text,
            box: prev.box.union(curr.box)
          )
        } else {
          merged.append(curr)
        }
      }
      rows[r].items = merged
    }
  }

  private static func analyzeLeafRegion(_ items: [ObservationLine]) -> [OCRDocumentElement] {
    let rows = clusterRows(items, mergeCloseWords: true)
    guard rows.count >= 2 else { return paragraphsFromRows(rows) }

    // Split rows at vertical pitch jumps (e.g. gap between two stacked borderless tables)
    // and at prose / heading boundaries.
    let subBlocks = splitRowSequence(rows)
    var elements: [OCRDocumentElement] = []
    for block in subBlocks {
      elements.append(contentsOf: classifyRowBlock(block))
    }
    return elements
  }

  private static func splitRowSequence(_ rows: [RowCluster]) -> [[RowCluster]] {
    guard rows.count >= 3 else { return [rows] }
    let medianHeight = median(rows.map(\.height))

    var steps: [CGFloat] = []
    for i in 0..<(rows.count - 1) {
      let step = rows[i].midY - rows[i + 1].midY
      if step > 0 { steps.append(step) }
    }
    let sortedSteps = steps.sorted()
    let lowerSteps = Array(sortedSteps.prefix(max(1, (sortedSteps.count + 1) / 2)))
    let typicalStep = lowerSteps.isEmpty ? medianHeight * 1.5 : median(lowerSteps)
    let pitchJumpThreshold = max(typicalStep * 1.75, typicalStep + medianHeight * 1.05)

    var blocks: [[RowCluster]] = []
    var current: [RowCluster] = [rows[0]]
    for i in 0..<(rows.count - 1) {
      let upper = rows[i]
      let lower = rows[i + 1]
      let step = upper.midY - lower.midY
      let isProseBreak = isNarrativeProseRow(upper) || isNarrativeProseRow(lower)
      if step >= pitchJumpThreshold || isProseBreak {
        blocks.append(current)
        current = [lower]
      } else {
        current.append(lower)
      }
    }
    if !current.isEmpty { blocks.append(current) }

    // Further split any multi-row block if its upper and lower halves have incompatible multi-column grids.
    return blocks.flatMap { splitOnColumnGridTransition($0) }
  }

  private static func splitOnColumnGridTransition(_ rows: [RowCluster]) -> [[RowCluster]] {
    guard rows.count >= 4 else { return [rows] }
    // Look for a split point where both top (>= 2 multi-cell rows) and bottom (>= 2 multi-cell rows)
    // form valid tables with different column counts and poorly matching X anchors.
    for splitAt in 2...(rows.count - 2) {
      let top = Array(rows[0..<splitAt])
      let bottom = Array(rows[splitAt...])
      guard top.filter({ $0.items.count >= 2 }).count >= 2,
            bottom.filter({ $0.items.count >= 2 }).count >= 2 else { continue }
      let topTracks = buildColumnTracks(for: top)
      let bottomTracks = buildColumnTracks(for: bottom)
      guard topTracks.count >= 2, bottomTracks.count >= 2,
            topTracks.count != bottomTracks.count else { continue }

      let tolerance: CGFloat = 0.035
      let matchedTop = topTracks.filter { tt in
        bottomTracks.contains { bt in
          abs(tt.medianLeft - bt.medianLeft) <= tolerance ||
          abs(tt.medianCenter - bt.medianCenter) <= tolerance ||
          abs(tt.medianRight - bt.medianRight) <= tolerance
        }
      }.count
      let smallerCount = min(topTracks.count, bottomTracks.count)
      if matchedTop < smallerCount {
        return splitOnColumnGridTransition(top) + splitOnColumnGridTransition(bottom)
      }
    }
    return [rows]
  }

  private static func classifyRowBlock(_ rawRows: [RowCluster]) -> [OCRDocumentElement] {
    guard rawRows.count >= 2 else { return paragraphsFromRows(rawRows) }

    // Peel off leading or trailing 1-cell caption/title/footnote rows that don't belong inside the table grid.
    var rows = rawRows
    var leadingParagraphs: [OCRDocumentElement] = []
    var trailingParagraphs: [OCRDocumentElement] = []

    let multiCellIndices = rows.indices.filter { rows[$0].items.count >= 2 }
    guard multiCellIndices.count >= 2 else {
      return paragraphsFromRows(rows)
    }

    let firstMulti = multiCellIndices.first!
    let lastMulti = multiCellIndices.last!
    if firstMulti > 0 {
      let coreRows = Array(rows[firstMulti...lastMulti])
      let coreTracks = buildColumnTracks(for: coreRows)
      for idx in 0..<firstMulti {
        let candidate = rows[idx]
        if isStandaloneHeadingOrNote(candidate, comparedTo: coreRows, tracks: coreTracks) {
          leadingParagraphs.append(.paragraph(text: candidate.items.map(\.text).joined(separator: " "), boundingBox: candidate.boundingBox))
        } else {
          // Stop peeling once a row belongs to the table (e.g. bordered/centered merged header right at 1x pitch).
          let remainingStart = idx
          rows = Array(rows[remainingStart...])
          return leadingParagraphs + classifyTrimmedTableOrParagraphs(rows, trailing: [])
        }
      }
      rows = Array(rows[firstMulti...])
    }

    // Recompute trailing single-cell rows on the remaining slice.
    let updatedMulti = rows.indices.filter { rows[$0].items.count >= 2 }
    if let updatedLast = updatedMulti.last, updatedLast < rows.count - 1 {
      let coreRows = Array(rows[0...updatedLast])
      let coreTracks = buildColumnTracks(for: coreRows)
      var cutFrom = rows.count
      for idx in stride(from: rows.count - 1, through: updatedLast + 1, by: -1) {
        if isStandaloneHeadingOrNote(rows[idx], comparedTo: coreRows, tracks: coreTracks) {
          trailingParagraphs.insert(
            .paragraph(text: rows[idx].items.map(\.text).joined(separator: " "), boundingBox: rows[idx].boundingBox),
            at: 0
          )
          cutFrom = idx
        } else {
          break
        }
      }
      rows = Array(rows[0..<cutFrom])
    }

    return leadingParagraphs + classifyTrimmedTableOrParagraphs(rows, trailing: trailingParagraphs)
  }

  private static func isStandaloneHeadingOrNote(
    _ row: RowCluster,
    comparedTo coreRows: [RowCluster],
    tracks: [ColumnTrack]
  ) -> Bool {
    guard row.items.count == 1, let item = row.items.first else { return false }
    if isNarrativeProseRow(row) { return true }
    guard tracks.count >= 2 else { return true }

    let alignTol: CGFloat = 0.032
    let alignsWithSingleColumn = tracks.contains { track in
      item.box.width <= track.width * 1.45 + 0.04 &&
      (abs(item.box.minX - track.medianLeft) <= alignTol ||
       abs(item.box.maxX - track.medianRight) <= alignTol ||
       abs(item.box.midX - track.medianCenter) <= alignTol)
    }
    if alignsWithSingleColumn {
      return false
    }
    // A 1-cell title above/below an unbordered table is treated as a standalone paragraph line.
    return true
  }

  private static func classifyTrimmedTableOrParagraphs(
    _ rows: [RowCluster],
    trailing: [OCRDocumentElement]
  ) -> [OCRDocumentElement] {
    guard let table = buildTableBlock(from: rows) else {
      return paragraphsFromRows(rows) + trailing
    }
    return [.table(table)] + trailing
  }

  private static func isNarrativeProseRow(_ row: RowCluster) -> Bool {
    guard row.items.count == 1, let item = row.items.first else { return false }
    let terminal: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";"]
    if item.text.count >= 24, let last = item.text.last, terminal.contains(last) {
      return true
    }
    return item.text.count >= 36 && item.box.width >= 0.72
  }

  /// Width-ascending atomic column track builder enforcing the Row-Exclusion Invariant:
  /// two distinct cells on the same row can never belong to the same atomic column track.
  private static func buildColumnTracks(for rows: [RowCluster]) -> [ColumnTrack] {
    struct IndexedCell {
      let row: Int
      let line: ObservationLine
    }
    var multiRowCells: [IndexedCell] = []
    for (r, row) in rows.enumerated() where row.items.count >= 2 {
      for item in row.items {
        multiRowCells.append(IndexedCell(row: r, line: item))
      }
    }
    guard multiRowCells.count >= 4 else { return [] }

    let medianHeight = median(multiRowCells.map(\.line.box.height))
    let alignTol = max(0.024, medianHeight * 0.75)

    // Narrowest cells establish atomic columns first so wider spanning headers never collapse two columns.
    let ordered = multiRowCells.sorted { $0.line.box.width < $1.line.box.width }
    var tracks: [ColumnTrack] = []

    for entry in ordered {
      let box = entry.line.box
      let overlappingIndices = tracks.indices.filter { idx in
        let t = tracks[idx]
        let overlap = min(box.maxX, t.maxX) - max(box.minX, t.minX)
        if overlap > min(box.width, t.width) * 0.2 { return true }
        let aligned = abs(box.minX - t.medianLeft) <= alignTol ||
          abs(box.maxX - t.medianRight) <= alignTol ||
          abs(box.midX - t.medianCenter) <= alignTol
        return aligned && overlap > -alignTol
      }

      if overlappingIndices.isEmpty {
        tracks.append(ColumnTrack(
          minX: box.minX,
          maxX: box.maxX,
          leftAnchors: [box.minX],
          rightAnchors: [box.maxX],
          centerAnchors: [box.midX],
          occupiedRows: [entry.row]
        ))
      } else if overlappingIndices.count == 1 {
        let idx = overlappingIndices[0]
        // Row-Exclusion Invariant: never merge two separate cells from the same row into one track,
        // and never expand a track so wide that it swallows a neighboring track.
        guard !tracks[idx].occupiedRows.contains(entry.row) else {
          // Separate column on the same row that happened to be close: create its own track if non-overlapping.
          let existing = tracks[idx]
          if box.maxX <= existing.minX + 0.004 || box.minX >= existing.maxX - 0.004 {
            tracks.append(ColumnTrack(
              minX: box.minX,
              maxX: box.maxX,
              leftAnchors: [box.minX],
              rightAnchors: [box.maxX],
              centerAnchors: [box.midX],
              occupiedRows: [entry.row]
            ))
          }
          continue
        }
        let proposedMinX = min(tracks[idx].minX, box.minX)
        let proposedMaxX = max(tracks[idx].maxX, box.maxX)
        let collidesWithNeighbor = tracks.indices.contains { otherIdx in
          guard otherIdx != idx else { return false }
          let other = tracks[otherIdx]
          let overlap = min(proposedMaxX, other.maxX) - max(proposedMinX, other.minX)
          return overlap > min(proposedMaxX - proposedMinX, other.width) * 0.25
        }
        if !collidesWithNeighbor {
          tracks[idx].minX = proposedMinX
          tracks[idx].maxX = proposedMaxX
          tracks[idx].leftAnchors.append(box.minX)
          tracks[idx].rightAnchors.append(box.maxX)
          tracks[idx].centerAnchors.append(box.midX)
          tracks[idx].occupiedRows.insert(entry.row)
        }
      } else {
        // Cell spans across 2+ established atomic tracks -> leave tracks separate (spanning cell!).
        continue
      }
    }

    tracks.sort { $0.minX < $1.minX }
    return tracks
  }

  private static func buildTableBlock(from rows: [RowCluster]) -> OCRTableBlock? {
    let multiRows = rows.filter { $0.items.count >= 2 }
    guard rows.count >= 2, multiRows.count >= 2 else { return nil }

    let tracks = buildColumnTracks(for: rows)
    guard tracks.count >= 2 else { return nil }

    // Require at least 2 column tracks to each have >= 2 aligned rows so accidental 2-line splits are rejected.
    let wellSupportedTracks = tracks.filter { $0.occupiedRows.count >= 2 }.count
    guard wellSupportedTracks >= 2 else { return nil }

    var cells: [OCRTableCell] = []
    var unionBox = rows[0].boundingBox
    for row in rows.dropFirst() {
      unionBox = unionBox.union(row.boundingBox)
    }

    for (r, row) in rows.enumerated() {
      // Map each observation in `row` to `colStart...colEnd`.
      var rowPlacements: [(range: ClosedRange<Int>, text: String)] = []
      for item in row.items {
        let colRange = assignColumnRange(for: item.box, tracks: tracks)
        if let existingIdx = rowPlacements.firstIndex(where: { $0.range.overlaps(colRange) }) {
          let prev = rowPlacements[existingIdx]
          let combinedRange = min(prev.range.lowerBound, colRange.lowerBound)...max(prev.range.upperBound, colRange.upperBound)
          let joiner = needsSpaceBetween(prev.text, item.text) ? " " : ""
          rowPlacements[existingIdx] = (combinedRange, prev.text + joiner + item.text)
        } else {
          rowPlacements.append((colRange, item.text))
        }
      }
      rowPlacements.sort { $0.range.lowerBound < $1.range.lowerBound }
      for placement in rowPlacements {
        cells.append(OCRTableCell(
          text: placement.text,
          rowRange: r...r,
          columnRange: placement.range
        ))
      }
    }

    let block = OCRTableBlock(
      boundingBox: unionBox,
      rowCount: rows.count,
      columnCount: tracks.count,
      cells: cells
    )
    return block.nonEmptyCellCount >= 2 ? block : nil
  }

  private static func assignColumnRange(for box: CGRect, tracks: [ColumnTrack]) -> ClosedRange<Int> {
    var spanned: [Int] = []
    for (idx, track) in tracks.enumerated() {
      let overlap = min(box.maxX, track.maxX) - max(box.minX, track.minX)
      let coversTrack = overlap >= min(track.width * 0.35, box.width * 0.35) ||
        (box.minX <= track.medianCenter && box.maxX >= track.medianCenter)
      if coversTrack {
        spanned.append(idx)
      }
    }
    if let first = spanned.first, let last = spanned.last {
      return first...last
    }

    // Snap narrow cell (e.g. a single digit) to the closest column track by anchor distance.
    var bestIdx = 0
    var bestDist = CGFloat.infinity
    for (idx, track) in tracks.enumerated() {
      let horizontalGap: CGFloat
      if box.maxX < track.minX { horizontalGap = track.minX - box.maxX }
      else if box.minX > track.maxX { horizontalGap = box.minX - track.maxX }
      else { horizontalGap = 0 }
      let anchorDist = min(
        abs(box.minX - track.medianLeft),
        abs(box.maxX - track.medianRight),
        abs(box.midX - track.medianCenter)
      )
      let score = horizontalGap * 2 + anchorDist
      if score < bestDist {
        bestDist = score
        bestIdx = idx
      }
    }
    return bestIdx...bestIdx
  }

  private static func paragraphsFromLeaf(_ items: [ObservationLine]) -> [OCRDocumentElement] {
    paragraphsFromRows(clusterRows(items, mergeCloseWords: true))
  }

  private static func paragraphsFromRows(_ rows: [RowCluster]) -> [OCRDocumentElement] {
    rows.compactMap { row in
      let text = row.items.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }
      return .paragraph(text: text, boundingBox: row.boundingBox)
    }
  }

  // MARK: - Unified 2D Multi-Table Canvas Composition (TSV + HTML)

  private struct PlacedCell: Sendable {
    let text: String
    let row: Int
    let col: Int
    let rowSpan: Int
    let colSpan: Int
  }

  private struct HorizontalBand: Sendable {
    var lanes: [[OCRDocumentElement]]
    var laneXBounds: [(minX: CGFloat, maxX: CGFloat)]
    var containsTable: Bool
  }

  static func composeStructuredOutput(elements: [OCRDocumentElement]) -> OCRRecognizedContent? {
    guard elements.contains(where: \.isTable) else { return nil }

    let bands = groupIntoHorizontalBands(elements)
    guard !bands.isEmpty else { return nil }

    // Precompute lane column widths. When multiple bands share an aligned multi-lane
    // dashboard layout (e.g. 2x2 grid of 4 tables), align right-hand lane start columns!
    let bandLaneWidths: [[Int]] = bands.map { band in
      band.lanes.map { lane in
        lane.map { element in
          switch element {
          case .table(let t): max(1, t.columnCount)
          case .paragraph: 1
          }
        }.max() ?? 1
      }
    }

    let alignedDashboardLaneWidths: [Int]? = computeAlignedDashboardWidths(bands: bands, bandLaneWidths: bandLaneWidths)

    var placedCells: [PlacedCell] = []
    var currentRow = 0
    var maxColumnCount = 1

    for (bandIdx, band) in bands.enumerated() {
      if bandIdx > 0 {
        let prevBand = bands[bandIdx - 1]
        // Insert 1 blank separator row between two table bands (or after a table before the next section).
        if prevBand.containsTable {
          currentRow += 1
        }
      }

      var colCursor = 0
      var bandHeight = 0

      for (laneIdx, lane) in band.lanes.enumerated() {
        if laneIdx > 0 {
          colCursor += 1 // 1 blank separator column between side-by-side tables/lanes
        }
        let laneStartCol = colCursor
        let allocatedWidth: Int
        if let aligned = alignedDashboardLaneWidths, band.lanes.count == aligned.count {
          allocatedWidth = aligned[laneIdx]
        } else {
          allocatedWidth = bandLaneWidths[bandIdx][laneIdx]
        }

        var laneRowOffset = 0
        for (elemIdx, element) in lane.enumerated() {
          if elemIdx > 0 {
            let prev = lane[elemIdx - 1]
            if prev.isTable {
              laneRowOffset += 1 // Blank separator row between stacked tables in the same lane
            }
          }
          switch element {
          case .table(let table):
            for cell in table.cells {
              let r0 = max(0, cell.rowRange.lowerBound)
              let r1 = min(max(0, table.rowCount - 1), cell.rowRange.upperBound)
              let c0 = max(0, cell.columnRange.lowerBound)
              let c1 = min(max(0, table.columnCount - 1), cell.columnRange.upperBound)
              guard r0 <= r1, c0 <= c1 else { continue }
              placedCells.append(PlacedCell(
                text: cell.text,
                row: currentRow + laneRowOffset + r0,
                col: laneStartCol + c0,
                rowSpan: r1 - r0 + 1,
                colSpan: c1 - c0 + 1
              ))
            }
            laneRowOffset += max(1, table.rowCount)
          case .paragraph(let text, _):
            placedCells.append(PlacedCell(
              text: text,
              row: currentRow + laneRowOffset,
              col: laneStartCol,
              rowSpan: 1,
              colSpan: 1
            ))
            laneRowOffset += 1
          }
        }

        bandHeight = max(bandHeight, laneRowOffset)
        colCursor = laneStartCol + allocatedWidth
        maxColumnCount = max(maxColumnCount, colCursor)
      }

      currentRow += max(1, bandHeight)
    }

    let totalRows = max(1, currentRow)
    let totalCols = max(1, maxColumnCount)
    let tsv = renderTSV(placedCells: placedCells, totalRows: totalRows, totalCols: totalCols)
    let html = renderHTML(placedCells: placedCells, totalRows: totalRows, totalCols: totalCols)
    return OCRRecognizedContent(text: tsv, html: html)
  }

  private static func groupIntoHorizontalBands(_ elements: [OCRDocumentElement]) -> [HorizontalBand] {
    // Sort top-to-bottom (maxY descending in Vision normalized coordinates).
    let sorted = elements.sorted {
      abs($0.boundingBox.maxY - $1.boundingBox.maxY) > 0.015
        ? $0.boundingBox.maxY > $1.boundingBox.maxY
        : $0.boundingBox.minX < $1.boundingBox.minX
    }

    var rawBands: [(items: [OCRDocumentElement], minY: CGFloat, maxY: CGFloat)] = []
    for element in sorted {
      let box = element.boundingBox
      var joinedBandIndex: Int?
      for idx in rawBands.indices {
        let band = rawBands[idx]
        let overlapY = min(box.maxY, band.maxY) - max(box.minY, band.minY)
        let minHeight = max(0.001, min(box.height, band.maxY - band.minY))
        guard overlapY / minHeight >= 0.28 else { continue }

        // Side-by-side elements in the same horizontal band must not vertically stack in the same X range,
        // UNLESS this band already has another X-disjoint element (e.g. 1 tall table on left, 2 small stacked on right).
        let overlapsAllX = band.items.allSatisfy { existing in
          let overlapX = min(box.maxX, existing.boundingBox.maxX) - max(box.minX, existing.boundingBox.minX)
          let minWidth = max(0.001, min(box.width, existing.boundingBox.width))
          return overlapX / minWidth >= 0.25
        }
        if !overlapsAllX {
          joinedBandIndex = idx
          break
        }
      }

      if let idx = joinedBandIndex {
        rawBands[idx].items.append(element)
        rawBands[idx].minY = min(rawBands[idx].minY, box.minY)
        rawBands[idx].maxY = max(rawBands[idx].maxY, box.maxY)
      } else {
        rawBands.append((items: [element], minY: box.minY, maxY: box.maxY))
      }
    }

    rawBands.sort { $0.maxY > $1.maxY }

    return rawBands.map { raw in
      // Partition band items into left-to-right X-lanes (merging items that overlap horizontally into the same lane).
      let xSorted = raw.items.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
      var lanes: [(items: [OCRDocumentElement], minX: CGFloat, maxX: CGFloat)] = []
      for item in xSorted {
        let box = item.boundingBox
        if let lastIdx = lanes.indices.last {
          let overlapX = min(box.maxX, lanes[lastIdx].maxX) - max(box.minX, lanes[lastIdx].minX)
          let minW = max(0.001, min(box.width, lanes[lastIdx].maxX - lanes[lastIdx].minX))
          if overlapX / minW >= 0.25 {
            lanes[lastIdx].items.append(item)
            lanes[lastIdx].minX = min(lanes[lastIdx].minX, box.minX)
            lanes[lastIdx].maxX = max(lanes[lastIdx].maxX, box.maxX)
            continue
          }
        }
        lanes.append((items: [item], minX: box.minX, maxX: box.maxX))
      }
      for idx in lanes.indices {
        lanes[idx].items.sort { $0.boundingBox.maxY > $1.boundingBox.maxY }
      }
      return HorizontalBand(
        lanes: lanes.map(\.items),
        laneXBounds: lanes.map { ($0.minX, $0.maxX) },
        containsTable: raw.items.contains(where: \.isTable)
      )
    }
  }

  private static func computeAlignedDashboardWidths(
    bands: [HorizontalBand],
    bandLaneWidths: [[Int]]
  ) -> [Int]? {
    let multiLaneIndices = bands.indices.filter { bands[$0].lanes.count >= 2 }
    guard multiLaneIndices.count >= 2 else { return nil }
    let laneCount = bands[multiLaneIndices[0]].lanes.count
    guard multiLaneIndices.allSatisfy({ bands[$0].lanes.count == laneCount }) else { return nil }

    // Check that corresponding lanes across multi-lane bands occupy overlapping horizontal intervals.
    let referenceBounds = bands[multiLaneIndices[0]].laneXBounds
    let lanesAlignHorizontally = multiLaneIndices.dropFirst().allSatisfy { bIdx in
      (0..<laneCount).allSatisfy { lIdx in
        let a = referenceBounds[lIdx]
        let b = bands[bIdx].laneXBounds[lIdx]
        let overlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        return overlap > 0 || abs(a.minX - b.minX) <= 0.08
      }
    }
    guard lanesAlignHorizontally else { return nil }

    return (0..<laneCount).map { lIdx in
      multiLaneIndices.map { bandLaneWidths[$0][lIdx] }.max() ?? 1
    }
  }

  // MARK: - TSV & HTML Rendering and Conversion

  private static func renderTSV(placedCells: [PlacedCell], totalRows: Int, totalCols: Int) -> String {
    var grid = Array(repeating: Array(repeating: "", count: totalCols), count: totalRows)
    // Maintain the right-most structural column per row so empty cells inside a table stay aligned
    // without adding spurious trailing tabs on blank separator rows or narrower stacked tables.
    var rowMaxOccupiedCol = Array(repeating: -1, count: totalRows)

    for cell in placedCells where cell.row >= 0 && cell.row < totalRows && cell.col >= 0 && cell.col < totalCols {
      grid[cell.row][cell.col] = cell.text
      if !cell.text.isEmpty {
        rowMaxOccupiedCol[cell.row] = max(rowMaxOccupiedCol[cell.row], cell.col)
      }
    }

    var lines: [String] = []
    lines.reserveCapacity(totalRows)
    for r in 0..<totalRows {
      let lastCol = rowMaxOccupiedCol[r]
      if lastCol < 0 {
        lines.append("")
      } else {
        let encodedRow = (0...lastCol).map { quoteTSVCell(grid[r][$0]) }.joined(separator: "\t")
        lines.append(encodedRow)
      }
    }
    return lines.joined(separator: "\n")
  }

  static func quoteTSVCell(_ value: String) -> String {
    guard value.contains("\t") || value.contains("\n") || value.contains("\r") || value.contains("\"") else {
      return value
    }
    let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
    return "\"\(escaped)\""
  }

  private static func renderHTML(placedCells: [PlacedCell], totalRows: Int, totalCols: Int) -> String {
    var anchorMap: [Int: [Int: PlacedCell]] = [:]
    for cell in placedCells {
      if anchorMap[cell.row]?[cell.col] == nil {
        anchorMap[cell.row, default: [:]][cell.col] = cell
      }
    }

    var covered = Array(repeating: Array(repeating: false, count: totalCols), count: totalRows)
    var html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
    html += "<style>table{border-collapse:collapse;}br{mso-data-placement:same-cell;}</style>"
    html += "</head><body><table>"

    for r in 0..<totalRows {
      html += "<tr>"
      for c in 0..<totalCols {
        if covered[r][c] { continue }
        if let cell = anchorMap[r]?[c] {
          let maxRSpan = min(cell.rowSpan, totalRows - r)
          var effectiveCSpan = min(cell.colSpan, totalCols - c)
          for cc in c..<(c + effectiveCSpan) where covered[r][cc] {
            effectiveCSpan = max(1, cc - c)
            break
          }
          for rr in r..<(r + maxRSpan) {
            for cc in c..<(c + effectiveCSpan) {
              covered[rr][cc] = true
            }
          }
          var attrs = ""
          if maxRSpan > 1 { attrs += " rowspan=\"\(maxRSpan)\"" }
          if effectiveCSpan > 1 { attrs += " colspan=\"\(effectiveCSpan)\"" }
          html += "<td\(attrs)>\(escapeHTMLCell(cell.text))</td>"
        } else {
          covered[r][c] = true
          html += "<td></td>"
        }
      }
      html += "</tr>"
    }

    html += "</table></body></html>"
    return html
  }

  static func escapeHTMLCell(_ text: String) -> String {
    guard !text.isEmpty else { return "" }
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .components(separatedBy: "\n")
    return lines.map { line in
      var out = ""
      out.reserveCapacity(line.count)
      for ch in line {
        switch ch {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        case "\"": out += "&quot;"
        default: out.append(ch)
        }
      }
      return out
    }.joined(separator: "<br style=\"mso-data-placement:same-cell;\" />")
  }

  /// Parses RFC-4180 TSV (preserving empty cells, blank separator rows, and quoted in-cell newlines/tabs).
  static func parseTSV(_ text: String) -> [[String]] {
    guard !text.isEmpty else { return [] }
    var rows: [[String]] = []
    var currentRow: [String] = []
    var currentCell = ""
    var inQuotes = false
    let chars = Array(text)
    var i = 0

    while i < chars.count {
      let ch = chars[i]
      if inQuotes {
        if ch == "\"" {
          if i + 1 < chars.count && chars[i + 1] == "\"" {
            currentCell.append("\"")
            i += 2
            continue
          } else {
            inQuotes = false
            i += 1
            continue
          }
        } else {
          currentCell.append(ch)
          i += 1
          continue
        }
      } else {
        if ch == "\"" && currentCell.isEmpty {
          inQuotes = true
          i += 1
          continue
        } else if ch == "\t" {
          currentRow.append(currentCell)
          currentCell = ""
          i += 1
          continue
        } else if ch == "\r" {
          currentRow.append(currentCell)
          rows.append(currentRow)
          currentRow = []
          currentCell = ""
          if i + 1 < chars.count && chars[i + 1] == "\n" { i += 2 } else { i += 1 }
          continue
        } else if ch == "\n" {
          currentRow.append(currentCell)
          rows.append(currentRow)
          currentRow = []
          currentCell = ""
          i += 1
          continue
        } else {
          currentCell.append(ch)
          i += 1
          continue
        }
      }
    }
    currentRow.append(currentCell)
    rows.append(currentRow)
    return rows
  }

  static func formatTSV(_ rows: [[String]]) -> String {
    rows.map { row in
      guard let lastNonEmpty = row.lastIndex(where: { !$0.isEmpty }) else { return "" }
      return row[0...lastNonEmpty].map(quoteTSVCell).joined(separator: "\t")
    }.joined(separator: "\n")
  }

  static func isTabularTSV(_ text: String) -> Bool {
    guard text.contains("\t") else { return false }
    let rows = parseTSV(text)
    let nonEmptyRows = rows.filter { row in row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    guard nonEmptyRows.count >= 2 else { return false }
    let multiColRows = nonEmptyRows.filter { $0.count >= 2 }.count
    return multiColRows >= 2 || (nonEmptyRows.count >= 2 && multiColRows >= 1 && nonEmptyRows.map(\.count).max() ?? 0 >= 2)
  }

  /// Synthesizes a rectangular HTML `<table>` from TSV when explicit merged-cell HTML is unavailable.
  static func html(forTSV text: String) -> String? {
    guard isTabularTSV(text) else { return nil }
    let rows = parseTSV(text)
    let totalRows = rows.count
    let totalCols = rows.map(\.count).max() ?? 0
    guard totalRows >= 2, totalCols >= 2 else { return nil }

    var placed: [PlacedCell] = []
    for (r, row) in rows.enumerated() {
      for (c, cellText) in row.enumerated() where !cellText.isEmpty {
        placed.append(PlacedCell(text: cellText, row: r, col: c, rowSpan: 1, colSpan: 1))
      }
    }
    return renderHTML(placedCells: placed, totalRows: totalRows, totalCols: totalCols)
  }

  /// Preserves `rowspan` and `colspan` from an original HTML table when cells are translated via TSV.
  static func repopulateHTML(_ templateHTML: String?, translatedTSV: String) -> String? {
    guard let templateHTML, !templateHTML.isEmpty, isTabularTSV(translatedTSV) else {
      return html(forTSV: translatedTSV)
    }
    let translatedRows = parseTSV(translatedTSV)
    guard !translatedRows.isEmpty else { return html(forTSV: translatedTSV) }

    // Parse `<tr...>` and `<td ...>...</td>` spans from our generated HTML template.
    guard let tableStart = templateHTML.range(of: "<table>"),
          let tableEnd = templateHTML.range(of: "</table>") else {
      return html(forTSV: translatedTSV)
    }

    let bodySlice = String(templateHTML[tableStart.upperBound..<tableEnd.lowerBound])
    let trParts = bodySlice.components(separatedBy: "<tr>").dropFirst()
    guard trParts.count == translatedRows.count else {
      return html(forTSV: translatedTSV)
    }

    // Reconstruct covered grid to track exact (row, col) of every `<td...>`.
    var covered: [Int: Set<Int>] = [:]
    var rebuiltBody = ""

    for (r, trRaw) in trParts.enumerated() {
      guard let trClose = trRaw.range(of: "</tr>") else { return html(forTSV: translatedTSV) }
      let tdSection = String(trRaw[..<trClose.lowerBound])
      rebuiltBody += "<tr>"

      var c = 0
      var scanIndex = tdSection.startIndex
      while let tdOpen = tdSection.range(of: "<td", range: scanIndex..<tdSection.endIndex),
            let tagClose = tdSection.range(of: ">", range: tdOpen.upperBound..<tdSection.endIndex),
            let tdEnd = tdSection.range(of: "</td>", range: tagClose.upperBound..<tdSection.endIndex) {
        while covered[r]?.contains(c) == true { c += 1 }
        let attrString = String(tdSection[tdOpen.upperBound..<tagClose.lowerBound])
        let rSpan = parseSpanAttribute("rowspan", in: attrString) ?? 1
        let cSpan = parseSpanAttribute("colspan", in: attrString) ?? 1
        for rr in r..<(r + rSpan) {
          for cc in c..<(c + cSpan) {
            covered[rr, default: []].insert(cc)
          }
        }
        let translatedCell = (r < translatedRows.count && c < translatedRows[r].count) ? translatedRows[r][c] : ""
        rebuiltBody += "<td\(attrString)>\(escapeHTMLCell(translatedCell))</td>"
        c += cSpan
        scanIndex = tdEnd.upperBound
      }
      rebuiltBody += "</tr>"
    }

    return String(templateHTML[..<tableStart.upperBound]) + rebuiltBody + String(templateHTML[tableEnd.lowerBound...])
  }

  private static func parseSpanAttribute(_ name: String, in attributes: String) -> Int? {
    guard let keyRange = attributes.range(of: "\(name)=\"") else { return nil }
    let rest = attributes[keyRange.upperBound...]
    guard let quoteEnd = rest.firstIndex(of: "\""),
          let val = Int(rest[..<quoteEnd]), val >= 1 else { return nil }
    return val
  }

  // MARK: - Live Text Glyph Reconciliation

  /// Reconciles Vision-extracted cell strings against Live Text's higher-accuracy CJK/Latin
  /// transcript so border-adjacent glyph confusions (e.g. "［标" / "昆标" vs "鼠标") are corrected
  /// without altering any cell already confirmed by Live Text.
  static func reconcileWithLiveText(elements: [OCRDocumentElement], liveText: String) -> [OCRDocumentElement] {
    guard !liveText.isEmpty, elements.contains(where: \.isTable) else { return elements }

    let rawLiveTokens = liveText
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard !rawLiveTokens.isEmpty else { return elements }

    // Collect every individual non-empty line across all elements in order.
    struct SlotRef {
      let elementIndex: Int
      let cellIndex: Int?
      let lineIndex: Int
      let text: String
    }

    var slots: [SlotRef] = []
    for (eIdx, element) in elements.enumerated() {
      switch element {
      case .table(let block):
        for (cIdx, cell) in block.cells.enumerated() where !cell.text.isEmpty {
          let cellLines = cell.text.components(separatedBy: "\n")
          for (lIdx, line) in cellLines.enumerated() where !line.isEmpty {
            slots.append(SlotRef(elementIndex: eIdx, cellIndex: cIdx, lineIndex: lIdx, text: line))
          }
        }
      case .paragraph(let text, _):
        let pLines = text.components(separatedBy: "\n")
        for (lIdx, line) in pLines.enumerated() where !line.isEmpty {
          slots.append(SlotRef(elementIndex: eIdx, cellIndex: nil, lineIndex: lIdx, text: line))
        }
      }
    }
    guard !slots.isEmpty else { return elements }

    var liveClaimed = Array(repeating: false, count: rawLiveTokens.count)
    var slotConfirmed = Array(repeating: false, count: slots.count)
    var replacements: [Int: String] = [:]

    // Pass 1: Claim exact matches first so confirmed values are never altered.
    for (sIdx, slot) in slots.enumerated() {
      if let lIdx = rawLiveTokens.indices.first(where: { !liveClaimed[$0] && rawLiveTokens[$0] == slot.text }) {
        liveClaimed[lIdx] = true
        slotConfirmed[sIdx] = true
      } else if liveText.contains(slot.text) {
        slotConfirmed[sIdx] = true
      }
    }

    // Pass 2: Unique 1-character Hamming replacement among unclaimed Live Text tokens (length >= 2).
    for (sIdx, slot) in slots.enumerated() where !slotConfirmed[sIdx] {
      let chars = Array(slot.text)
      guard chars.count >= 2 else { continue }
      let candidates = rawLiveTokens.indices.filter { lIdx in
        guard !liveClaimed[lIdx] else { return false }
        let targetChars = Array(rawLiveTokens[lIdx])
        guard targetChars.count == chars.count else { return false }
        var diffs = 0
        for i in 0..<chars.count where chars[i] != targetChars[i] {
          diffs += 1
          if diffs > 1 { return false }
        }
        return diffs == 1
      }
      if candidates.count == 1 {
        let chosen = candidates[0]
        replacements[sIdx] = rawLiveTokens[chosen]
        liveClaimed[chosen] = true
        slotConfirmed[sIdx] = true
      }
    }

    // Pass 3: Exact-length sequence neighbor anchoring when slots align 1-to-1 with Live Text tokens.
    if slots.count == rawLiveTokens.count {
      let exactCount = slots.indices.filter { slots[$0].text == rawLiveTokens[$0] }.count
      if Double(exactCount) / Double(slots.count) >= 0.7 {
        for sIdx in slots.indices where !slotConfirmed[sIdx] {
          let prevMatches = sIdx == 0 || slots[sIdx - 1].text == rawLiveTokens[sIdx - 1]
          let nextMatches = sIdx == slots.count - 1 || slots[sIdx + 1].text == rawLiveTokens[sIdx + 1]
          if prevMatches && nextMatches && abs(slots[sIdx].text.count - rawLiveTokens[sIdx].count) <= 1 {
            replacements[sIdx] = rawLiveTokens[sIdx]
            slotConfirmed[sIdx] = true
          }
        }
      }
    }

    guard !replacements.isEmpty else { return elements }

    // Apply replacements back into a copy of `elements`.
    var updated = elements
    for (sIdx, newLine) in replacements {
      let ref = slots[sIdx]
      switch updated[ref.elementIndex] {
      case .table(let block):
        guard let cIdx = ref.cellIndex else { continue }
        var newCells = block.cells
        var lines = newCells[cIdx].text.components(separatedBy: "\n")
        if ref.lineIndex < lines.count {
          lines[ref.lineIndex] = newLine
          newCells[cIdx] = OCRTableCell(
            text: lines.joined(separator: "\n"),
            rowRange: newCells[cIdx].rowRange,
            columnRange: newCells[cIdx].columnRange
          )
          updated[ref.elementIndex] = .table(OCRTableBlock(
            boundingBox: block.boundingBox,
            rowCount: block.rowCount,
            columnCount: block.columnCount,
            cells: newCells
          ))
        }
      case .paragraph(let text, let box):
        var lines = text.components(separatedBy: "\n")
        if ref.lineIndex < lines.count {
          lines[ref.lineIndex] = newLine
          updated[ref.elementIndex] = .paragraph(text: lines.joined(separator: "\n"), boundingBox: box)
        }
      }
    }
    return updated
  }

  // MARK: - Helpers

  private static func needsSpaceBetween(_ left: String, _ right: String) -> Bool {
    guard let l = left.last, let r = right.first else { return false }
    return l.isASCII && r.isASCII && !l.isWhitespace && !r.isWhitespace
  }

  private static func median(_ values: [CGFloat]) -> CGFloat {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let mid = sorted.count / 2
    if sorted.count.isMultiple(of: 2) {
      return (sorted[mid - 1] + sorted[mid]) * 0.5
    }
    return sorted[mid]
  }
}
