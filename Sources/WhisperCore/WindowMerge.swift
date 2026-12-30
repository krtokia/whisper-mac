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
    /// The two windows rarely write the shared speech identically, so this lines the two up by their common
    /// runs: the repeat ends where the last run ends, provided the opening up to there is mostly shared and
    /// little of `previous` is left after it.
    static func repeatedPrefixLength(of text: String, after previous: String) -> Int {
        let tail = Array(normalized(previous).suffix(400))
        var head: [Character] = []
        var lengths: [Int] = []  // lengths[i]: characters of `text` consumed once head has i + 1 entries
        for (offset, character) in text.enumerated() where head.count < 400 {
            for letter in normalized(String(character)) {
                head.append(letter)
                lengths.append(offset + 1)
            }
        }
        let runs = matchingBlocks(tail, head).filter { $0.length >= 3 }.sorted { $0.right < $1.right }
        var shared = 0
        var repeated = 0
        for run in runs {
            shared += run.length
            let cut = run.right + run.length
            let unmatchedTail = tail.count - (run.left + run.length)
            if shared >= 6, Double(shared) / Double(cut) >= LectureConfiguration.overlapSimilarity,
               unmatchedTail <= max(10, cut / 5) {
                repeated = cut
            }
        }
        guard repeated > 0 else { return 0 }
        // A run can reach a letter into the next word; a cut inside a word goes back to where the word starts.
        let characters = Array(text)
        var length = lengths[repeated - 1]
        func inWord(_ index: Int) -> Bool { characters[index].isLetter || characters[index].isNumber }
        if length < characters.count, inWord(length) {
            while length > 0, inWord(length - 1) { length -= 1 }
        }
        return length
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

    /// Share of characters the two have in common, 0...1, as in SequenceMatcher.
    private static func similarity(_ left: [Character], _ right: [Character]) -> Double {
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        let matches = matchingBlocks(left, right).reduce(0) { $0 + $1.length }
        return 2 * Double(matches) / Double(left.count + right.count)
    }

    /// Common runs of the two in the same order, found as successive longest contiguous matches.
    private static func matchingBlocks(
        _ left: [Character], _ right: [Character]
    ) -> [(left: Int, right: Int, length: Int)] {
        guard !left.isEmpty, !right.isEmpty else { return [] }
        var blocks: [(left: Int, right: Int, length: Int)] = []
        var ranges = [(left.indices, right.indices)]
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
            blocks.append(best)
            if leftRange.lowerBound < best.left, rightRange.lowerBound < best.right {
                ranges.append((leftRange.lowerBound..<best.left, rightRange.lowerBound..<best.right))
            }
            let leftEnd = best.left + best.length
            let rightEnd = best.right + best.length
            if leftEnd < leftRange.upperBound, rightEnd < rightRange.upperBound {
                ranges.append((leftEnd..<leftRange.upperBound, rightEnd..<rightRange.upperBound))
            }
        }
        return blocks
    }
}
