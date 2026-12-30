import Foundation

public struct LectureWindow: Codable, Equatable, Sendable {
    public let index: Int
    public let start: Double
    public let end: Double
    public let ownedStart: Double
    public let ownedEnd: Double
}

public enum WindowPlanner {
    public enum PlanningError: LocalizedError {
        case invalidDuration
        case invalidWindowSize

        public var errorDescription: String? {
            switch self {
            case .invalidDuration: return "녹음 길이를 확인할 수 없습니다."
            case .invalidWindowSize: return "전사 창은 겹침 길이보다 길어야 합니다."
            }
        }
    }

    public static func plan(
        duration: Double,
        windowSeconds: Double = LectureConfiguration.windowSeconds,
        overlapSeconds: Double = LectureConfiguration.overlapSeconds
    ) throws -> [LectureWindow] {
        guard duration.isFinite, duration > 0 else { throw PlanningError.invalidDuration }
        guard windowSeconds.isFinite, overlapSeconds >= 0, windowSeconds > overlapSeconds else {
            throw PlanningError.invalidWindowSize
        }

        let step = windowSeconds - overlapSeconds
        let halfOverlap = overlapSeconds / 2
        var windows: [LectureWindow] = []
        var start = 0.0
        while start < duration {
            let end = min(duration, start + windowSeconds)
            windows.append(LectureWindow(
                index: windows.count,
                start: start,
                end: end,
                ownedStart: windows.last?.ownedEnd ?? 0,
                ownedEnd: end == duration ? end : end - halfOverlap
            ))
            if end == duration { break }
            start += step
        }
        return windows
    }
}

public struct TranscriptWord: Codable, Equatable, Sendable {
    public let text: String
    public let start: Double
    public let end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct TranscriptSegment: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    public let avgLogprob: Double?
    public let compressionRatio: Double?
    public let noSpeechProb: Double?
    public let words: [TranscriptWord]

    public init(start: Double, end: Double, text: String, avgLogprob: Double? = nil,
                compressionRatio: Double? = nil, noSpeechProb: Double? = nil,
                words: [TranscriptWord] = []) {
        self.start = start
        self.end = end
        self.text = text
        self.avgLogprob = avgLogprob.flatMap { $0.isFinite ? $0 : nil }
        self.compressionRatio = compressionRatio.flatMap { $0.isFinite ? $0 : nil }
        self.noSpeechProb = noSpeechProb.flatMap { $0.isFinite ? $0 : nil }
        self.words = words
    }

    var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func replacingText(_ text: String) -> Self {
        Self(start: start, end: end, text: text, avgLogprob: avgLogprob,
             compressionRatio: compressionRatio, noSpeechProb: noSpeechProb, words: words)
    }

    /// The part of the segment made of words whose midpoint is at or after `time`, or nil if none remain.
    func keepingWords(from time: Double) -> TranscriptSegment? {
        let kept = words.filter { $0.start + ($0.end - $0.start) / 2 >= time }
        guard let first = kept.first else { return nil }
        if kept.count == words.count { return self }
        // Whisper word tokens carry their own leading spaces; plain words need a separator.
        let spaced = kept.contains { $0.text.first?.isWhitespace == true || $0.text.last?.isWhitespace == true }
        let joined = kept.map(\.text).joined(separator: spaced ? "" : " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return TranscriptSegment(start: first.start, end: end, text: joined, avgLogprob: avgLogprob,
                                 compressionRatio: compressionRatio, noSpeechProb: noSpeechProb, words: kept)
    }

    /// The segment without the opening text that repeats the end of `previous`, starting at `time`;
    /// nil if nothing else remains. Used when there are no word timings to cut by.
    func droppingRepeatedStart(of previous: String, from time: Double) -> TranscriptSegment? {
        let repeated = WindowMerge.repeatedPrefixLength(of: text, after: previous)
        guard repeated > 0 else { return self }
        let rest = text.dropFirst(repeated).drop { !$0.isLetter && !$0.isNumber }
        guard !rest.isEmpty else { return nil }
        return TranscriptSegment(start: max(start, time), end: end, text: String(rest), avgLogprob: avgLogprob,
                                 compressionRatio: compressionRatio, noSpeechProb: noSpeechProb)
    }
}

public enum TranscriptFormat {
    public static func text(_ segments: [TranscriptSegment]) -> String {
        var lines: [String] = []
        var lastMinute: Int?
        for segment in segments where segment.hasText {
            guard segment.start.isFinite, let minute = Int(exactly: (max(0, segment.start) / 60).rounded(.down)) else {
                continue
            }
            if minute != lastMinute {
                let label = minute < 10 ? "0\(minute)" : String(minute)
                lines.append("[\(label):00]")
                lastMinute = minute
            }
            let line = segment.text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            lines.append(line)
        }
        return lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
    }
}
