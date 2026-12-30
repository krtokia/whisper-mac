import Foundation

public protocol LectureDecoder: Sendable {
    func decode(
        audioURL: URL, window: LectureWindow, pass: DecodePass, glossary: Glossary, previousText: String
    ) async throws -> [TranscriptSegment]
}

public protocol PostProcessor: Sendable {
    func process(
        audioURL: URL, window: LectureWindow, selected: [TranscriptSegment], candidates: [WindowCandidate]
    ) async throws -> [TranscriptSegment]
}

public struct DisabledPostProcessor: PostProcessor {
    public init() {}

    public func process(
        audioURL: URL, window: LectureWindow, selected: [TranscriptSegment], candidates: [WindowCandidate]
    ) async throws -> [TranscriptSegment] {
        selected
    }
}

public struct WindowCandidate: Codable, Sendable {
    public let pass: DecodePass
    public let segments: [TranscriptSegment]
    public let evidence: QualityEvidence?
    public let score: Double?
    public let error: String?

    init(pass: DecodePass, segments: [TranscriptSegment], boundaryStart: Double?) {
        self.pass = pass
        self.segments = segments
        let quality = TranscriptQuality.analyse(segments, boundaryStart: boundaryStart)
        evidence = quality
        score = quality.score
        error = nil
    }

    init(pass: DecodePass, error: Error) {
        self.pass = pass
        segments = []
        evidence = nil
        score = nil
        self.error = error.localizedDescription
    }

    /// Seconds of audio covered by segments that carry text, counting overlapping segments once.
    var coverage: Double {
        var total = 0.0
        var coveredUntil = -Double.infinity
        for segment in segments.filter(\.hasText).sorted(by: { $0.start < $1.start }) {
            let start = max(segment.start, coveredUntil)
            if segment.end > start { total += segment.end - start }
            coveredUntil = max(coveredUntil, segment.end)
        }
        return total
    }

    static func choose(baseline: Self, retries: [Self]) -> Self {
        guard let baselineScore = baseline.score else { return baseline }
        let hasBaselineText = baseline.segments.contains(where: \.hasText)
        // The score only counts flagged segments, so a retry that drops most of the speech would look best.
        let requiredCoverage = baseline.coverage * LectureConfiguration.minimumRetainedCoverage
        var chosen = baseline
        var topScore = baselineScore
        for retry in retries {
            guard let score = retry.score, score > topScore,
                  score >= baselineScore + LectureConfiguration.minimumImprovement,
                  !hasBaselineText || retry.segments.contains(where: \.hasText),
                  retry.coverage >= requiredCoverage else { continue }
            chosen = retry
            topScore = score
        }
        return chosen
    }
}

public struct WindowReport: Codable, Sendable {
    public let window: LectureWindow
    public let candidates: [WindowCandidate]
    public let selected: DecodePass
}

public struct LectureOutput: Sendable {
    public let segments: [TranscriptSegment]
    public let baselineSegments: [TranscriptSegment]
    public let windows: [WindowReport]

    public func replacingSegments(_ segments: [TranscriptSegment]) -> Self {
        Self(segments: segments, baselineSegments: baselineSegments, windows: windows)
    }
}

public enum LectureProgress: Sendable, Equatable {
    case transcribing(current: Int, total: Int)
    case verifying(current: Int, total: Int)
}

public struct LecturePipeline: Sendable {
    private let decoder: any LectureDecoder
    private let postProcessor: any PostProcessor

    public init(decoder: any LectureDecoder, postProcessor: any PostProcessor = DisabledPostProcessor()) {
        self.decoder = decoder
        self.postProcessor = postProcessor
    }

    public func run(
        audioURL: URL, duration: Double, glossary: Glossary,
        progress: @Sendable (LectureProgress) async -> Void = { _ in }
    ) async throws -> LectureOutput {
        let windows = try WindowPlanner.plan(duration: duration)
        var transcript: [TranscriptSegment] = []
        var raw: [TranscriptSegment] = []
        var reports: [WindowReport] = []
        var previous: [TranscriptSegment] = []

        for window in windows {
            try Task.checkCancellation()
            await progress(.transcribing(current: window.index + 1, total: windows.count))
            let context = previous.filter { $0.hasText && $0.end <= window.start }
                .map(\.text).joined(separator: " ").suffix(LectureConfiguration.contextCharacters)
            let baseline = try await candidate(
                .baseline, audioURL: audioURL, window: window, glossary: glossary, context: String(context)
            )
            raw.append(contentsOf: baseline.segments)

            var retries: [WindowCandidate] = []
            if baseline.evidence?.needsRetry == true {
                await progress(.verifying(current: window.index + 1, total: windows.count))
                for pass in [DecodePass.withoutContext, .widerSampling] {
                    do {
                        retries.append(try await candidate(
                            pass, audioURL: audioURL, window: window, glossary: glossary, context: String(context)
                        ))
                    } catch {
                        try Task.checkCancellation()
                        if error is CancellationError { throw error }
                        retries.append(WindowCandidate(pass: pass, error: error))
                    }
                }
            }

            let selected = WindowCandidate.choose(baseline: baseline, retries: retries)
            let candidates = [baseline] + retries
            // Continue from where the kept transcript actually ends, since the two windows cut segments differently.
            let coveredUntil = window.index == 0 ? nil : transcript.map(\.end).max() ?? window.start
            let owned = WindowMerge.ownedSegments(
                selected.segments, by: window, after: coveredUntil,
                previousText: transcript.suffix(4).map(\.text).joined(separator: " ")
            )
            let unique = WindowMerge.removingDuplicates(owned, after: previous, windowStart: window.start)
            let processed = try await postProcessor.process(
                audioURL: audioURL, window: window, selected: unique, candidates: candidates
            )
            try Task.checkCancellation()
            let originalText = unique.map(\.text).joined(separator: " ")
            let proposedText = processed.map(\.text).joined(separator: " ")
            let kept = CharacterCountCheck.keepsLength(original: originalText, proposed: proposedText) ? processed : unique
            transcript.append(contentsOf: kept)
            previous = kept
            reports.append(WindowReport(window: window, candidates: candidates, selected: selected.pass))
        }

        return LectureOutput(
            segments: transcript.sorted { $0.start < $1.start },
            baselineSegments: raw.sorted { $0.start < $1.start },
            windows: reports
        )
    }

    private func candidate(
        _ pass: DecodePass, audioURL: URL, window: LectureWindow, glossary: Glossary, context: String
    ) async throws -> WindowCandidate {
        try Task.checkCancellation()
        let segments = try await decoder.decode(
            audioURL: audioURL, window: window, pass: pass, glossary: glossary,
            previousText: pass.profile.carriesContext ? context : ""
        )
        try Task.checkCancellation()
        return WindowCandidate(pass: pass, segments: segments.sorted { $0.start < $1.start },
                               boundaryStart: window.index == 0 ? nil : window.start)
    }
}
