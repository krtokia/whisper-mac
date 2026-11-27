import Foundation
import XCTest
@testable import WhisperCore

final class PipelineTests: XCTestCase {
    private let source = URL(fileURLWithPath: "/audio/수업_03주차_1강.mp3")

    func testPipelineRetriesOnlyRiskyWindowAndKeepsBaselineAndReport() async throws {
        let decoder = ScriptedDecoder()
        let progress = ProgressHistory()
        let output = try await LecturePipeline(decoder: decoder).run(
            audioURL: source, duration: 500, glossary: Glossary(text: "용어")
        ) { await progress.append($0) }

        XCTAssertEqual(output.segments.map(\.text), ["앞 문맥", "경계의 첫 발화", "뒤쪽 내용"])
        XCTAssertEqual(output.baselineSegments.map(\.text), ["앞 문맥", "경계의 첫 발화", "위험한 원본"])
        XCTAssertEqual(output.windows.map(\.selected), [.baseline, .widerSampling])
        XCTAssertEqual(output.windows[0].candidates.map(\.pass), [.baseline])
        let retries = output.windows[1].candidates
        XCTAssertEqual(retries.map(\.pass), [.baseline, .withoutContext, .widerSampling])
        XCTAssertNil(retries[1].score)
        XCTAssertNotNil(retries[1].error)
        XCTAssertEqual(retries[2].score, 96.5)

        let calls = await decoder.calls
        XCTAssertEqual(calls.map(\.context), ["", "앞 문맥", "", "앞 문맥"])
        XCTAssertEqual(calls.map(\.terms), Array(repeating: ["용어"], count: 4))
        let updates = await progress.events
        XCTAssertEqual(updates, [.transcribing(current: 1, total: 2), .transcribing(current: 2, total: 2),
                                 .verifying(current: 2, total: 2)])

        let report = try JSONDecoder().decode([WindowReport].self, from: JSONEncoder().encode(output.windows))
        XCTAssertEqual(report.map(\.selected), [.baseline, .widerSampling])
    }

    func testPostProcessorCanInspectWindowButLargeTextLossFallsBack() async throws {
        let decoder = ScriptedDecoder()
        let processor = DeletingPostProcessor()
        let output = try await LecturePipeline(decoder: decoder, postProcessor: processor).run(
            audioURL: source, duration: 480, glossary: Glossary(text: "")
        )
        let observedSource = await processor.source
        XCTAssertEqual(observedSource, source)
        XCTAssertEqual(output.segments.map(\.text), ["앞 문맥", "경계의 첫 발화"])
    }

    func testCancellationFromRetryStopsLecture() async throws {
        let decoder = ScriptedDecoder(cancelDuringRetry: true)
        do {
            _ = try await LecturePipeline(decoder: decoder).run(
                audioURL: source, duration: 500, glossary: Glossary(text: "")
            )
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            let passes = await decoder.calls.map(\.pass)
            XCTAssertEqual(passes, [.baseline, .baseline, .withoutContext])
        }
    }
}

private actor ScriptedDecoder: LectureDecoder {
    struct Call: Sendable {
        let pass: DecodePass
        let context: String
        let terms: [String]
    }

    private let cancelDuringRetry: Bool
    private(set) var calls: [Call] = []

    init(cancelDuringRetry: Bool = false) {
        self.cancelDuringRetry = cancelDuringRetry
    }

    func decode(audioURL: URL, window: LectureWindow, pass: DecodePass, glossary: Glossary,
                previousText: String) async throws -> [TranscriptSegment] {
        calls.append(Call(pass: pass, context: previousText, terms: glossary.terms))
        if window.index == 0 {
            return [segment(450, 455, "앞 문맥"), segment(466, 474, "경계의 첫 발화")]
        }
        switch pass {
        case .baseline:
            return [segment(470, 480, "위험한 원본", log: -2, compression: 3, silence: 0.8)]
        case .withoutContext:
            if cancelDuringRetry { throw CancellationError() }
            throw FixtureError.retry
        case .widerSampling:
            return [segment(472, 476, "경계의 첫 발화!"), segment(487, 490, "뒤쪽 내용")]
        }
    }
}

private enum FixtureError: Error { case retry }

private actor ProgressHistory {
    private(set) var events: [LectureProgress] = []

    func append(_ event: LectureProgress) { events.append(event) }
}

private actor DeletingPostProcessor: PostProcessor {
    private(set) var source: URL?

    func process(audioURL: URL, window: LectureWindow, selected: [TranscriptSegment],
                 candidates: [WindowCandidate]) async throws -> [TranscriptSegment] {
        source = audioURL
        return []
    }
}
