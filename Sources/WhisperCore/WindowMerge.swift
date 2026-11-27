import Foundation

enum WindowMerge {
    /// Segments this window contributes. `coveredUntil` is where the transcript kept from earlier windows ends;
    /// when given, the window starts there instead of at its fixed owned start, so speech the previous window
    /// dropped at the boundary is not lost. A segment that straddles that point keeps only its later words.
    static func ownedSegments(
        _ segments: [TranscriptSegment], by window: LectureWindow, after coveredUntil: Double? = nil
    ) -> [TranscriptSegment] {
        let lower = coveredUntil ?? window.ownedStart
        return segments.compactMap { segment in
            let midpoint = segment.start + (segment.end - segment.start) / 2
            guard midpoint < window.ownedEnd || (window.ownedEnd == window.end && midpoint == window.end) else {
                return nil
            }
            if coveredUntil != nil, segment.start < lower, lower < segment.end, !segment.words.isEmpty {
                return segment.keepingWords(from: lower)
            }
            return midpoint >= lower ? segment : nil
        }
    }

    static func removingDuplicates(
        _ current: [TranscriptSegment], after previous: [TranscriptSegment], windowStart: Double
    ) -> [TranscriptSegment] {
        let overlap = windowStart...(windowStart + LectureConfiguration.overlapSeconds)
        let preceding = previous.filter { overlap.contains($0.end) }.map { normalized($0.text) }
        return current.filter { segment in
            guard overlap.contains(segment.start), !preceding.isEmpty else { return true }
            let currentText = normalized(segment.text)
            return !preceding.contains { similar($0, currentText) }
        }
    }

    private static func normalized(_ text: String) -> [Character] {
        text.precomposedStringWithCanonicalMapping.lowercased().filter { $0.isLetter || $0.isNumber }.map { $0 }
    }

    private static func similar(_ left: [Character], _ right: [Character]) -> Bool {
        guard !left.isEmpty, !right.isEmpty else { return false }
        if left == right { return true }

        let total = Double(left.count + right.count)
        let threshold = LectureConfiguration.duplicateSimilarity
        guard 2 * Double(min(left.count, right.count)) / total >= threshold else { return false }

        // Count matching characters in successive longest contiguous matches, as in SequenceMatcher.
        var ranges = [(left.indices, right.indices)]
        var matches = 0
        while let (leftRange, rightRange) = ranges.popLast() {
            var best = (left: leftRange.lowerBound, right: rightRange.lowerBound, length: 0)
            var previousRow = Array(repeating: 0, count: rightRange.count + 1)
            var row = previousRow
            for i in leftRange {
                for (column, j) in rightRange.enumerated() {
                    let length = left[i] == right[j] ? previousRow[column] + 1 : 0
                    row[column + 1] = length
                    if length > best.length {
                        best = (i - length + 1, j - length + 1, length)
                    }
                }
                swap(&previousRow, &row)
            }
            guard best.length > 0 else { continue }
            matches += best.length
            if 2 * Double(matches) / total >= threshold { return true }
            if leftRange.lowerBound < best.left, rightRange.lowerBound < best.right {
                ranges.append((leftRange.lowerBound..<best.left, rightRange.lowerBound..<best.right))
            }
            let leftEnd = best.left + best.length
            let rightEnd = best.right + best.length
            if leftEnd < leftRange.upperBound, rightEnd < rightRange.upperBound {
                ranges.append((leftEnd..<leftRange.upperBound, rightEnd..<rightRange.upperBound))
            }
        }
        return false
    }
}
