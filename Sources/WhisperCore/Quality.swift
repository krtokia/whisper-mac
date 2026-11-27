import Foundation

public enum QualityFlag: String, Codable, Sendable {
    case repetition = "repetition_density"
    case lowConfidence = "low_confidence"
    case compression
    case silence
    case wordTiming = "word_timing"
    case boundary = "boundary_context"
}

public struct QualityEvidence: Codable, Equatable, Sendable {
    public let flags: [QualityFlag]
    public let repetitionDensity: Double
    public let risk: Double
    public let lowConfidenceCount: Int
    public let compressionCount: Int
    public let silenceCount: Int

    public var needsRetry: Bool {
        risk >= LectureConfiguration.retryRisk && flags.contains { $0 != .repetition }
    }

    public var score: Double {
        let value = LectureConfiguration.baseScore
            - LectureConfiguration.riskPenalty * risk
            - LectureConfiguration.lowConfidencePenalty * Double(lowConfidenceCount)
            - LectureConfiguration.compressionPenalty * Double(compressionCount)
            - LectureConfiguration.silencePenalty * Double(silenceCount)
        return (value * 1_000).rounded() / 1_000
    }
}

public enum TranscriptQuality {
    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}_]+"#)

    public static func repetitionDensity(_ text: String) -> Double {
        let normalized = text.precomposedStringWithCanonicalMapping.lowercased()
        let matches = wordPattern.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized))
        let words = matches.compactMap { match in Range(match.range, in: normalized).map { normalized[$0] } }
        let size = LectureConfiguration.repetitionGramSize
        let count = words.count - size + 1
        guard count > 0 else { return 0 }
        let distinct = Set((0..<count).map { words[$0..<($0 + size)].joined(separator: " ") })
        return Double(count - distinct.count) / Double(count)
    }

    public static func analyse(_ segments: [TranscriptSegment], boundaryStart: Double?) -> QualityEvidence {
        let density = repetitionDensity(segments.map(\.text).joined(separator: " "))
        let lowConfidence = segments.filter { segment in
            segment.avgLogprob.map { $0 < LectureConfiguration.logProbabilityThreshold } ?? false
        }.count
        let compression = segments.filter { segment in
            segment.compressionRatio.map { $0 > LectureConfiguration.compressionThreshold } ?? false
        }.count
        let silence = segments.filter { segment in
            segment.noSpeechProb.map { $0 > LectureConfiguration.silenceProbabilityThreshold } ?? false
        }.count
        let wordTiming = segments.contains { segment in
            segment.words.contains { word in
                let duration = word.end - word.start
                return duration < LectureConfiguration.minimumWordSeconds - 1e-9
                    || duration > LectureConfiguration.maximumWordSeconds + 1e-9
            }
        }
        let boundary = boundaryStart.map { start in
            segments.contains { abs($0.start - start) < LectureConfiguration.boundarySeconds }
        } ?? false

        var flags: [QualityFlag] = []
        if density >= LectureConfiguration.repetitionThreshold { flags.append(.repetition) }
        if lowConfidence > 0 { flags.append(.lowConfidence) }
        if compression > 0 { flags.append(.compression) }
        if silence > 0 { flags.append(.silence) }
        if wordTiming { flags.append(.wordTiming) }
        if boundary { flags.append(.boundary) }

        let risk = min(1, LectureConfiguration.flagWeight * Double(flags.count)
                       + LectureConfiguration.repetitionWeight * density)
        return QualityEvidence(flags: flags, repetitionDensity: (density * 10_000).rounded() / 10_000,
                               risk: (risk * 10_000).rounded() / 10_000,
                               lowConfidenceCount: lowConfidence, compressionCount: compression,
                               silenceCount: silence)
    }
}
