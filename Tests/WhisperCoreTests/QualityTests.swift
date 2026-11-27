import XCTest
@testable import WhisperCore

final class QualityTests: XCTestCase {
    func testQualityUsesAllFlagsAndPenaltyCounts() {
        let segments = [
            segment(0, 2, "가 나 다 가 나 다", log: -1.1, compression: 2.5, silence: 0.61),
            segment(2, 3, "가 나 다", log: -2, words: [TranscriptWord(text: "가", start: 2, end: 2.02)])
        ]
        let evidence = TranscriptQuality.analyse(segments, boundaryStart: 0)
        XCTAssertEqual(evidence.flags, [.repetition, .lowConfidence, .compression, .silence, .wordTiming, .boundary])
        XCTAssertEqual(evidence.repetitionDensity, 0.5714)
        XCTAssertEqual(evidence.risk, 0.8)
        XCTAssertEqual(evidence.lowConfidenceCount, 2)
        XCTAssertEqual(evidence.compressionCount, 1)
        XCTAssertEqual(evidence.silenceCount, 1)
        XCTAssertEqual(evidence.score, 59)
        XCTAssertTrue(evidence.needsRetry)
    }

    func testQualityThresholdsExcludeTheirExactValues() {
        let threshold = segment(20, 23, "일 이", log: -1, compression: 2.4, silence: 0.6, words: [
            TranscriptWord(text: "일", start: 20, end: 20.04),
            TranscriptWord(text: "이", start: 21, end: 23)
        ])
        let evidence = TranscriptQuality.analyse([threshold], boundaryStart: 0)
        XCTAssertEqual(evidence.flags, [])
        XCTAssertEqual(evidence.score, 100)
        XCTAssertFalse(evidence.needsRetry)
        XCTAssertEqual(TranscriptQuality.analyse([segment(19.99, 21, "경계")], boundaryStart: 0).flags, [.boundary])
        XCTAssertEqual(TranscriptQuality.analyse([segment(30, 33, "긴 단어", words: [
            TranscriptWord(text: "긴", start: 30, end: 32.01)
        ])], boundaryStart: nil).flags, [.wordTiming])
    }

    func testRepetitionUsesTrigramsAndAloneNeverTriggersRecovery() {
        XCTAssertEqual(TranscriptQuality.repetitionDensity("A b c. a B c!"), 0.25)
        XCTAssertEqual(TranscriptQuality.repetitionDensity("한 두"), 0)
        let repeated = segment(0, 10, Array(repeating: "반복", count: 30).joined(separator: " "))
        let evidence = TranscriptQuality.analyse([repeated], boundaryStart: nil)
        XCTAssertEqual(evidence.flags, [.repetition])
        XCTAssertGreaterThan(evidence.risk, LectureConfiguration.retryRisk)
        XCTAssertFalse(evidence.needsRetry)
    }

    func testCandidateMustImproveByAtLeastThreePointsAndMustKeepText() {
        let short = segment(0, 1, "발화", compression: 3)
        let baseline = WindowCandidate(pass: .baseline, segments: [short, short], boundaryStart: nil)
        let exact = WindowCandidate(pass: .withoutContext, segments: [short], boundaryStart: nil)
        let empty = WindowCandidate(pass: .widerSampling, segments: [], boundaryStart: nil)
        XCTAssertEqual(exact.score! - baseline.score!, 3)
        XCTAssertEqual(WindowCandidate.choose(baseline: baseline, retries: [exact, empty]).pass, .withoutContext)

        let silent = segment(0, 1, "발화", silence: 0.8)
        let doubleSilence = WindowCandidate(pass: .baseline, segments: [silent, silent], boundaryStart: nil)
        let singleSilence = WindowCandidate(pass: .withoutContext, segments: [silent], boundaryStart: nil)
        XCTAssertEqual(WindowCandidate.choose(baseline: doubleSilence, retries: [singleSilence]).pass, .baseline)
    }

    func testCandidateThatDropsMostSpeechIsNotChosen() {
        let full = (0..<60).map { index in
            segment(Double(index) * 8, Double(index) * 8 + 8, "문장 \(index) 고유 \(index * 7)", log: index < 3 ? -1.2 : -0.3)
        }
        let baseline = WindowCandidate(pass: .baseline, segments: full, boundaryStart: nil)
        let sparse = WindowCandidate(pass: .withoutContext, segments: [segment(0, 8, "문장 하나", log: -0.3)], boundaryStart: nil)
        XCTAssertGreaterThan(sparse.score!, baseline.score! + 3)
        XCTAssertEqual(WindowCandidate.choose(baseline: baseline, retries: [sparse]).pass, .baseline)

        // A cleaner retry that still covers the speech is chosen.
        let clean = WindowCandidate(pass: .widerSampling, segments: full.map { segment($0.start, $0.end, $0.text, log: -0.3) },
                                    boundaryStart: nil)
        XCTAssertEqual(WindowCandidate.choose(baseline: baseline, retries: [sparse, clean]).pass, .widerSampling)
        XCTAssertEqual(baseline.coverage, 480)
        XCTAssertEqual(WindowCandidate(pass: .baseline, segments: [segment(0, 4, "가"), segment(2, 6, "나"), segment(9, 9, "다")],
                                       boundaryStart: nil).coverage, 6)
    }
}
