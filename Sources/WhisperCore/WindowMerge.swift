import Foundation

enum WindowMerge {
    static func ownedSegments(_ segments: [TranscriptSegment], by window: LectureWindow) -> [TranscriptSegment] {
        segments.filter {
            let midpoint = $0.start + ($0.end - $0.start) / 2
            return midpoint >= window.ownedStart
                && (midpoint < window.ownedEnd || (window.ownedEnd == window.end && midpoint == window.end))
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
