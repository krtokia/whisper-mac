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
