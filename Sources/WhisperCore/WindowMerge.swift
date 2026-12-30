import Foundation

enum WindowMerge {
    /// Segments this window contributes. `coveredUntil` is where the transcript kept from earlier windows ends;
    /// when given, the window starts there instead of at its fixed owned start, so speech the previous window
    /// dropped at the boundary is not lost. A segment that straddles that point keeps only its later words, or,
    /// without word timings, its text minus the opening that repeats `previousText` (the kept transcript's end).
    static func ownedSegments(
        _ segments: [TranscriptSegment], by window: LectureWindow, after coveredUntil: Double? = nil,
        previousText: String = ""
    ) -> [TranscriptSegment] {
        let lower = coveredUntil ?? window.ownedStart
        return segments.compactMap { segment in
            let midpoint = segment.start + (segment.end - segment.start) / 2
            guard midpoint < window.ownedEnd || (window.ownedEnd == window.end && midpoint == window.end) else {
                return nil
            }
            if coveredUntil != nil, segment.start < lower, lower < segment.end {
                if !segment.words.isEmpty { return segment.keepingWords(from: lower) }
                // No timings to cut by, and the segment runs past the covered time: keep it rather than lose speech.
                return segment.droppingRepeatedStart(of: previousText, from: lower)
            }
            return midpoint >= lower ? segment : nil
        }
    }

    /// How many leading characters of `text` repeat the end of `previous`, comparing letters and digits only.
    /// The two windows may spell the shared speech slightly differently, so the match is by similarity, anchored
    /// on the last few characters so it cannot run past the repeated part.
    static func repeatedPrefixLength(of text: String, after previous: String) -> Int {
        let tail = Array(normalized(previous).suffix(400))
        var head: [Character] = []
        var lengths: [Int] = []  // lengths[i]: characters of `text` consumed once head has i + 1 entries
        for (offset, character) in text.enumerated() {
            for letter in normalized(String(character)) {
                head.append(letter)
                lengths.append(offset + 1)
            }
        }
        let anchor = 3
        guard tail.count >= anchor, head.count >= anchor else { return 0 }
        // A longer cut that runs past the repeat still looks fairly alike, so take the closest match, not the longest.
        var best = (count: 0, ratio: 0.0)
        for count in stride(from: min(tail.count, head.count), through: anchor, by: -1) {
            guard head[(count - anchor)..<count].elementsEqual(tail.suffix(anchor)) else { continue }
            let ratio = similarity(Array(tail.suffix(count)), Array(head.prefix(count)))
            if ratio >= LectureConfiguration.overlapSimilarity, ratio > best.ratio { best = (count, ratio) }
        }
        return best.count == 0 ? 0 : lengths[best.count - 1]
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
        let threshold = LectureConfiguration.duplicateSimilarity
        guard 2 * Double(min(left.count, right.count)) / Double(left.count + right.count) >= threshold else {
            return false
        }
        return similarity(left, right) >= threshold
    }

    /// Share of characters the two have in common, 0...1, counted as in SequenceMatcher:
    /// successive longest contiguous matches.
    private static func similarity(_ left: [Character], _ right: [Character]) -> Double {
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        let total = Double(left.count + right.count)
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
            if leftRange.lowerBound < best.left, rightRange.lowerBound < best.right {
                ranges.append((leftRange.lowerBound..<best.left, rightRange.lowerBound..<best.right))
            }
            let leftEnd = best.left + best.length
            let rightEnd = best.right + best.length
            if leftEnd < leftRange.upperBound, rightEnd < rightRange.upperBound {
                ranges.append((leftEnd..<leftRange.upperBound, rightEnd..<rightRange.upperBound))
            }
        }
        return 2 * Double(matches) / total
    }
}
