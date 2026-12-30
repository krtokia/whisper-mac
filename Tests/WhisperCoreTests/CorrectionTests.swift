import XCTest
@testable import WhisperCore

final class CorrectionTests: XCTestCase {
    private struct Scripted: CorrectionBackend {
        let answer: @Sendable (String) throws -> String
        func reply(system: String, user: String) async throws -> String { try answer(user) }
    }

    private struct Offline: LocalizedError {
        var errorDescription: String? { "연결할 수 없습니다." }
    }

    private func segment(_ start: Double, _ text: String) -> TranscriptSegment {
        TranscriptSegment(start: start, end: start + 5, text: text)
    }

    func testAppliesWordSwapsAndRejectsRewrites() async throws {
        let backend = Scripted { _ in
            """
            답: {"fixes": [{"from": "유효설비", "to": "유휴설비"},
                           {"from": "치과 가기 참 싫어하죠", "to": "치과 방문을 꺼리죠"},
                           {"from": "시", "to": "의"},
                           {"from": "없는 말", "to": "있는 말"}]}
            """
        }
        var log = CorrectionLog(method: "test")
        let result = try await TranscriptCorrector(backend: backend, slides: "", glossary: Glossary(text: ""))
            .correct([segment(0, "공장의 유효설비를 씁니다."), segment(5, "치과 가기 참 싫어하죠. 시장에서")], log: &log)

        XCTAssertEqual(result.map(\.text), ["공장의 유휴설비를 씁니다.", "치과 가기 참 싫어하죠. 시장에서"])
        XCTAssertEqual(log.applied, [AppliedFix(from: "유효설비", to: "유휴설비", at: 0)])
        XCTAssertEqual(log.rejected.map(\.from), ["치과 가기 참 싫어하죠", "시", "없는 말"])
    }

    func testFailedRequestKeepsTheTextAndIsNoted() async throws {
        var log = CorrectionLog(method: "test")
        let segments = [segment(0, "그대로 둡니다.")]
        let result = try await TranscriptCorrector(
            backend: Scripted { _ in throw Offline() }, slides: "", glossary: Glossary(text: "")
        ).correct(segments, log: &log)

        XCTAssertEqual(result, segments)
        XCTAssertEqual(log.failures, ["연결할 수 없습니다."])
        XCTAssertTrue(log.failedEntirely)
    }

    func testEachPieceIsCorrectedFromItsOwnAnswer() async throws {
        let long = String(repeating: "가", count: 1_000)
        let backend = Scripted { user in
            user.contains("세태") ? #"{"fixes":[{"from":"세태","to":"쇠퇴"}]}"# : #"{"fixes":[]}"#
        }
        var log = CorrectionLog(method: "test")
        let result = try await TranscriptCorrector(backend: backend, slides: "교안", glossary: Glossary(text: "쇠퇴"))
            .correct([segment(0, long), segment(5, long + " 세태가 됐죠"), segment(10, "세태는 그대로")], log: &log)

        XCTAssertEqual(TranscriptCorrector.pieces(of: result), [0..<1, 1..<3])
        XCTAssertTrue(result[1].text.hasSuffix("쇠퇴가 됐죠"))
        XCTAssertEqual(result[2].text, "쇠퇴는 그대로")
    }

    func testSlideIsMatchedByCourseWeekAndLecture() {
        let lecture = URL(fileURLWithPath: "/x/마케팅관리론_01주차_2강.mp3")
        let names = ["이진희_마케팅관리론1-1.pdf", "이진희_마케팅관리론1-2.pdf", "이진희_마케팅관리론11-2.pdf", "회계원리1-2.pdf"]
        XCTAssertEqual(SlideMatch.pick(names, for: lecture), "이진희_마케팅관리론1-2.pdf")
        XCTAssertEqual(SlideMatch.pick(names + ["마케팅관리론_01주차_2강.pdf"], for: lecture), "마케팅관리론_01주차_2강.pdf")
        XCTAssertNil(SlideMatch.pick(names + ["마케팅관리론 1주 2강.pdf"], for: lecture))
        XCTAssertNil(SlideMatch.pick(names, for: URL(fileURLWithPath: "/x/녹음.mp3")))
    }

    func testSlideIsMatchedByContentWhenOneStandsOut() {
        func slide(_ topic: String) -> String {
            "가나다라마바사아자차카타".map { "\(topic)낱말\($0)" }.joined(separator: " ") + " 마케팅 관리 강의"
        }
        let slides = ["a.pdf": slide("유통"), "b.pdf": slide("가격"), "c.pdf": slide("촉진"), "d.pdf": slide("제품")]
        let spoken = "가나다라마바사아자".map { "가격낱말\($0)을 보면" }.joined(separator: " ") + " 마케팅 관리 강의 유통낱말가"
        XCTAssertEqual(SlideMatch.pick(slides, matching: spoken), "b.pdf")
        XCTAssertNil(SlideMatch.pick(slides, matching: "마케팅 관리 강의 이야기만 합니다"))
        XCTAssertNil(SlideMatch.pick(["a.pdf": slide("유통"), "b.pdf": slide("유통")], matching: slide("유통")))
    }

    func testSlideTextDropsLinesRepeatedOnMostPages() {
        let pages = (1...4).map { "숭실사이버대학교\n\($0)쪽 내용" }
        XCTAssertEqual(SlideText.joined(pages: pages), "1쪽 내용\n2쪽 내용\n3쪽 내용\n4쪽 내용")
    }
}
