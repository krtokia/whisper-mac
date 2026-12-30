import Foundation
import XCTest
@testable import WhisperCore

final class TranscriptTests: XCTestCase {
    func testWindowPlanningSplitsOverlapAndCoversLongLecture() throws {
        let windows = try WindowPlanner.plan(duration: 3_900)
        XCTAssertEqual(windows.count, 9)
        XCTAssertEqual(windows[0], LectureWindow(index: 0, start: 0, end: 480, ownedStart: 0, ownedEnd: 471))
        XCTAssertEqual(windows[1], LectureWindow(index: 1, start: 462, end: 942, ownedStart: 471, ownedEnd: 933))
        XCTAssertEqual(windows.last?.ownedEnd, 3_900)
        for (previous, next) in zip(windows, windows.dropFirst()) {
            XCTAssertEqual(previous.end - next.start, 18)
            XCTAssertEqual(previous.ownedEnd, next.ownedStart)
        }
    }

    func testWindowPlanningDoesNotAddOverlapOnlyTail() throws {
        XCTAssertEqual(try WindowPlanner.plan(duration: 480).count, 1)
        XCTAssertEqual(try WindowPlanner.plan(duration: 942).count, 2)
        let windows = try WindowPlanner.plan(duration: 480.1)
        XCTAssertEqual(windows.last?.ownedStart, 471)
        XCTAssertEqual(windows.last?.ownedEnd, 480.1)
    }

    func testRejectsInvalidWindowInputs() {
        XCTAssertThrowsError(try WindowPlanner.plan(duration: 0))
        XCTAssertThrowsError(try WindowPlanner.plan(duration: .infinity))
        XCTAssertThrowsError(try WindowPlanner.plan(duration: 90, windowSeconds: 18, overlapSeconds: 18))
        XCTAssertThrowsError(try WindowPlanner.plan(duration: 90, windowSeconds: 30, overlapSeconds: -1))
    }

    func testMinuteFormatSkipsBlankSegmentsAndDoesNotWrapAtHour() {
        let segments = [
            segment(0, 1, " \n"),
            segment(5, 9, " 시작 "),
            segment(59.99, 60.1, "첫째 줄\n  같은 세그먼트"),
            segment(61, 62, "이어서"),
            segment(3_600, 3_601, "60분"),
            segment(3_661, 3_663, "61분")
        ]
        XCTAssertEqual(
            TranscriptFormat.text(segments),
            "[00:00]\n시작\n첫째 줄 같은 세그먼트\n[01:00]\n이어서\n[60:00]\n60분\n[61:00]\n61분\n"
        )
        XCTAssertEqual(TranscriptFormat.text([segment(0, 1, " ")]), "")
    }

    func testFilenameMatchesOnlyExpectedSuffix() {
        let url = URL(fileURLWithPath: "/audio/마케팅_관리론_03주차_12강.MP3")
        XCTAssertEqual(LectureFilename.course(in: url), "마케팅_관리론")
        XCTAssertEqual(LectureFilename.resultName(for: url), "마케팅_관리론_03주차_12강.txt")
        for name in ["과목_3주차_1강.mp3", "_03주차_1강.mp3", "과목_03주차_1강 복사본.mp3", "과목_03주차_1강.wav"] {
            XCTAssertNil(LectureFilename.course(in: URL(fileURLWithPath: name)))
        }
    }

    func testGlossaryDeduplicatesAndCutsTokensFromTheFront() {
        let glossary = Glossary(text: " 과목\r\n\n교수\n과목\n전문용어 ")
        XCTAssertEqual(glossary.terms, ["과목", "교수", "전문용어"])
        XCTAssertEqual(glossary.fileText, "과목\n교수\n전문용어\n")
        var calls: [String] = []
        let tokens = glossary.promptTokens(limit: 4) {
            calls.append($0)
            return calls.count == 1 ? [1, 2, 3] : [4, 5, 6]
        }
        XCTAssertEqual(calls, [" 과목", ", 교수"])
        XCTAssertEqual(tokens, [1, 2, 3, 4])
        XCTAssertEqual(glossary.promptTokens(limit: 0) { _ in XCTFail("Token limit is zero"); return [] }, [])
    }

    func testCharacterCountIgnoresWhitespaceAndChecksBothDirections() {
        XCTAssertTrue(CharacterCountCheck.keepsLength(original: "가나다라 마바사아자차", proposed: "가나다라마바사아자"))
        XCTAssertFalse(CharacterCountCheck.keepsLength(original: "가나다라마바사아자차", proposed: "가나다라마바사아"))
        XCTAssertFalse(CharacterCountCheck.keepsLength(original: "일 이 삼", proposed: "일 이 삼 사"))
        XCTAssertTrue(CharacterCountCheck.keepsLength(original: "", proposed: " \n"))
        XCTAssertFalse(CharacterCountCheck.keepsLength(original: "", proposed: "추가"))
    }

    func testOwnershipUsesSegmentMidpointAndIncludesExactFinalTime() throws {
        let windows = try WindowPlanner.plan(duration: 500)
        let split = segment(470, 472, "중간점")
        XCTAssertEqual(WindowMerge.ownedSegments([split], by: windows[0]), [])
        XCTAssertEqual(WindowMerge.ownedSegments([split], by: windows[1]), [split])
        let final = segment(500, 500, "끝")
        XCTAssertEqual(WindowMerge.ownedSegments([final], by: windows[1]), [final])
    }

    func testFilenameMatchesDecomposedHangulFromTheFileSystem() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let decomposed = "마케팅관리론_03주차_1강.mp3".decomposedStringWithCanonicalMapping
        FileManager.default.createFile(atPath: folder.appendingPathComponent(decomposed).path, contents: Data())
        let listed = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        XCTAssertEqual(LectureFilename.course(in: listed), "마케팅관리론")
    }

    func testOwnershipContinuesFromWherePreviousWindowStopped() throws {
        let windows = try WindowPlanner.plan(duration: 960)
        // The first window heard one long segment whose midpoint is past its owned end, so it kept nothing there.
        XCTAssertEqual(WindowMerge.ownedSegments([segment(465, 480, "가 나 다")], by: windows[0]), [])
        // The second window cut the same speech in two; both halves must survive.
        let early = segment(462, 470, "가 나")
        let late = segment(470, 476, "다")
        XCTAssertEqual(WindowMerge.ownedSegments([early, late], by: windows[1]), [late])
        XCTAssertEqual(WindowMerge.ownedSegments([early, late], by: windows[1], after: 460), [early, late])
    }

    func testOwnershipTrimsStraddlingSegmentToWordsAfterCoveredTime() throws {
        let window = try WindowPlanner.plan(duration: 960)[1]
        let words = [TranscriptWord(text: " 이미", start: 470, end: 472), TranscriptWord(text: " 나온", start: 472, end: 474),
                     TranscriptWord(text: " 새", start: 474.5, end: 475), TranscriptWord(text: " 내용", start: 475, end: 476)]
        let straddling = segment(470, 476, "이미 나온 새 내용", log: -0.4, words: words)
        let kept = WindowMerge.ownedSegments([straddling], by: window, after: 474)
        XCTAssertEqual(kept.map(\.text), ["새 내용"])
        XCTAssertEqual(kept.first?.start, 474.5)
        XCTAssertEqual(kept.first?.avgLogprob, -0.4)
        XCTAssertEqual(kept.first?.words.count, 2)
        // Entirely before the covered time: dropped.
        XCTAssertEqual(WindowMerge.ownedSegments([straddling], by: window, after: 476), [])
        XCTAssertEqual(WindowMerge.ownedSegments([segment(470, 474, "낱말 없음")], by: window, after: 474), [])
    }

    func testOwnershipWithoutWordTimingsDropsOnlyTheRepeatedOpening() throws {
        let window = try WindowPlanner.plan(duration: 960)[1]
        let previous = "여기서 중요한 것은 숫자보다 흐름입니다. 113번 문장입니다."
        let straddling = segment(462, 489, "113번 문장입니다. 소비자 행동은 지난 시간에 배운 내용과 이어집니다.", log: -0.2)
        let kept = WindowMerge.ownedSegments([straddling], by: window, after: 480, previousText: previous)
        XCTAssertEqual(kept.map(\.text), ["소비자 행동은 지난 시간에 배운 내용과 이어집니다."])
        XCTAssertEqual(kept.first?.start, 480)
        XCTAssertEqual(kept.first?.end, 489)
        XCTAssertEqual(kept.first?.avgLogprob, -0.2)

        // Mostly before the covered time, but its end is new speech: the midpoint must not drop it.
        let mostlyCovered = segment(462, 484, "흐름입니다. 113번 문장입니다. 소비자 행동은 이어집니다.")
        XCTAssertEqual(
            WindowMerge.ownedSegments([mostlyCovered], by: window, after: 480, previousText: previous).map(\.text),
            ["소비자 행동은 이어집니다."]
        )
        // The two windows spelled the shared speech differently.
        let respelled = segment(462, 489, "이 부분은 칠판에 그림으로 정리하겠습니다. 백십삼 번 문장입니다. 소비자 행동은 이어집니다.")
        XCTAssertEqual(
            WindowMerge.ownedSegments([respelled], by: window, after: 480,
                                      previousText: "이 부분은 칠판의 그림으로 정리하겠습니다. 113번 문장입니다.").map(\.text),
            ["소비자 행동은 이어집니다."]
        )
        // The repeat opens with a different word.
        let reworded = segment(478, 490, "왜냐하면 나는 배가 고파서 떡볶이를 사먹고 포만감을 느끼겠죠. 내가 또 먹고 싶은 걸 먹는 거니까")
        XCTAssertEqual(
            WindowMerge.ownedSegments([reworded], by: window, after: 480,
                                      previousText: "그렇게 되면 나는 배가 고파서 떡볶이를 사 먹고 포만감을 느끼겠죠.").map(\.text),
            ["내가 또 먹고 싶은 걸 먹는 거니까"]
        )
        // The kept transcript ends with a word the repeat lacks.
        let trailing = segment(476, 489, "아니면 서비스를 해준다든가 이러면 뭐예요? 감동이 되는 거잖아요. 그러니까 우리가 기대했던 것에 못 미치면")
        XCTAssertEqual(
            WindowMerge.ownedSegments([trailing], by: window, after: 480,
                                      previousText: "아니면 서비스를 해준다든가 이러면 뭐예요? 감동이 되는 거잖아요, 그렇죠?").map(\.text),
            ["그러니까 우리가 기대했던 것에 못 미치면"]
        )
        // Nothing but the repeat: dropped. No recognisable repeat: kept whole rather than lost.
        XCTAssertEqual(
            WindowMerge.ownedSegments([segment(478, 481, " 113번 문장입니다.")], by: window, after: 480, previousText: previous),
            []
        )
        let unrelated = segment(470, 484, "전혀 다른 말로 시작하는 문장입니다. 소비자 행동은 이어집니다.")
        XCTAssertEqual(WindowMerge.ownedSegments([unrelated], by: window, after: 480, previousText: previous), [unrelated])
        XCTAssertEqual(WindowMerge.ownedSegments([unrelated], by: window, after: 480), [unrelated])
    }

    func testRepeatedOpeningDoesNotRunPastTheSharedSpeech() {
        // The sentence ending recurs right after the repeat; only the true repeat may go.
        let previous = "작년 통계를 보면 차이가 분명하게 드러납니다. 다음 주 과제와도 연결되는 내용입니다"
        let text = "다음 주 과제와도 연결되는 내용입니다. 중요한 내용입니다. 질문이 있으면 해주세요."
        let length = WindowMerge.repeatedPrefixLength(of: text, after: previous)
        XCTAssertEqual(String(text.dropFirst(length)), ". 중요한 내용입니다. 질문이 있으면 해주세요.")
        // The next sentence ends like the kept transcript does; cutting there would lose it.
        let kept = "56번 문장입니다. 가격 정책은 기업의 성과에 직접적인 영향을 줍니다. 다음 주 과제와도 연결되는 내용입니다."
        let next = "가격 정책은 기업의 성과에 직접적인 영향을 줍니다. 다음 주 과제와도 연결되는 내용입니다. 57번 문장입니다. 경쟁 분석은"
        XCTAssertEqual(String(next.dropFirst(WindowMerge.repeatedPrefixLength(of: next, after: kept))),
                       ". 57번 문장입니다. 경쟁 분석은")
        XCTAssertEqual(WindowMerge.repeatedPrefixLength(of: "새로운 문장입니다.", after: ""), 0)
    }

    func testBoundaryDuplicateUsesSimilarityAndOverlapOnBothSides() {
        let previous = [segment(467, 473, "ABC, 가나다! 라마바사아자차카타")]
        let repeated = segment(472, 474, "abc 가나다라마바사아자차카파")
        let different = segment(476, 479, "abc 가나다라마바사아자차파하")
        let outside = segment(481, 484, repeated.text)
        XCTAssertEqual(WindowMerge.removingDuplicates([repeated, different, outside], after: previous, windowStart: 462),
                       [different, outside])
        XCTAssertEqual(
            WindowMerge.removingDuplicates([repeated], after: [segment(456, 461, repeated.text)], windowStart: 462),
            [repeated]
        )
    }
}

func segment(_ start: Double, _ end: Double, _ text: String,
             log: Double? = nil, compression: Double? = nil, silence: Double? = nil,
             words: [TranscriptWord] = []) -> TranscriptSegment {
    TranscriptSegment(start: start, end: end, text: text, avgLogprob: log,
                      compressionRatio: compression, noSpeechProb: silence, words: words)
}
