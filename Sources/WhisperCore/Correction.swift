import Foundation

/// One replacement an assistant proposed for a mis-heard word.
public struct TextFix: Codable, Equatable, Sendable {
    public let from: String
    public let to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }

    /// Only a short phrase with a few changed characters counts as a mis-heard word; anything else is a rewrite.
    var isWordSwap: Bool {
        guard from.count >= LectureConfiguration.correctionMinimumCharacters,
              from.count <= LectureConfiguration.correctionMaximumCharacters,
              !to.isEmpty, from != to else { return false }
        let before = Array(from), after = Array(to)
        var head = 0
        while head < min(before.count, after.count), before[head] == after[head] { head += 1 }
        var tail = 0
        while tail < min(before.count, after.count) - head,
              before[before.count - 1 - tail] == after[after.count - 1 - tail] { tail += 1 }
        return max(before.count, after.count) - head - tail <= LectureConfiguration.correctionChangedCharacters
    }
}

public struct AppliedFix: Codable, Equatable, Sendable {
    public let from: String
    public let to: String
    /// Start of the segment the replacement was made in, in seconds.
    public let at: Double
}

/// What the correction step did, kept in the lecture's report.
public struct CorrectionLog: Codable, Sendable {
    public var method: String
    public var slides: String?
    public var applied: [AppliedFix]
    public var rejected: [TextFix]
    public var failures: [String]

    public init(method: String, slides: String? = nil, applied: [AppliedFix] = [],
                rejected: [TextFix] = [], failures: [String] = []) {
        self.method = method
        self.slides = slides
        self.applied = applied
        self.rejected = rejected
        self.failures = failures
    }

    /// True when the assistant could not be reached for any part of the lecture.
    public var failedEntirely: Bool { !failures.isEmpty && applied.isEmpty && rejected.isEmpty }
}

public protocol CorrectionBackend: Sendable {
    func reply(system: String, user: String) async throws -> String
}

public enum CorrectionPrompt {
    public static let system = """
    너는 한국어 강의 녹취록의 받아쓰기 오류를 찾는 교정자다.
    음성 인식기가 소리가 비슷한 다른 낱말로 잘못 받아쓴 곳만 찾는다.

    규칙:
    - 교안이나 용어집에 나오는 용어, 또는 문맥상 분명한 낱말을 소리가 비슷한 엉뚱한 낱말로 적은 경우만 고친다.
      예: 교안에 "유휴설비"가 있는데 녹취록에 "유효설비"라고 적힌 경우.
    - 소리가 비슷하지 않으면 고치지 않는다. 강사가 교안과 다른 낱말로 말한 것은 그대로 둔다.
    - 말투, 어미, 조사, 띄어쓰기, 군말, 문장부호는 절대 고치지 않는다. 구어체 그대로 둔다.
    - 뜻을 다듬거나 더 좋은 표현으로 바꾸지 않는다. 확실하지 않으면 고치지 않는다.
    - "from"은 녹취록에 있는 그대로의 글자여야 하고, 낱말 하나나 짧은 구(15자 이하)여야 한다.
    - 고칠 곳이 없으면 빈 목록을 낸다.

    JSON으로만 답한다: {"fixes": [{"from": "틀린 말", "to": "고친 말"}]}
    """

    public static func user(slides: String, glossary: Glossary, transcript: String) -> String {
        var parts: [String] = []
        if !slides.isEmpty { parts.append("## 교안\n" + slides) }
        if !glossary.terms.isEmpty { parts.append("## 용어집\n" + glossary.terms.joined(separator: ", ")) }
        parts.append("## 녹취록 일부\n" + transcript)
        return parts.joined(separator: "\n\n")
    }

    /// The replacements in an assistant's answer; text around the JSON object is ignored.
    public static func fixes(inReply reply: String) throws -> [TextFix] {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
              let object = try JSONSerialization.jsonObject(with: Data(reply[open...close].utf8)) as? [String: Any],
              let items = object["fixes"] as? [Any] else {
            throw CorrectionError.unreadableReply
        }
        return items.compactMap { item in
            guard let pair = item as? [String: Any],
                  let from = pair["from"] as? String, let to = pair["to"] as? String else { return nil }
            return TextFix(from: from, to: to)
        }
    }
}

public enum CorrectionError: LocalizedError {
    case unreadableReply

    public var errorDescription: String? { "교정 답변을 읽을 수 없습니다." }
}

public struct TranscriptCorrector: Sendable {
    private let backend: any CorrectionBackend
    private let slides: String
    private let glossary: Glossary

    public init(backend: any CorrectionBackend, slides: String, glossary: Glossary) {
        self.backend = backend
        self.slides = slides
        self.glossary = glossary
    }

    /// Asks for replacements piece by piece and applies the ones that pass the guards.
    /// A piece whose request fails keeps its text; the failure is noted in the log.
    public func correct(
        _ segments: [TranscriptSegment], log: inout CorrectionLog,
        progress: @Sendable (_ done: Int, _ total: Int) async -> Void = { _, _ in }
    ) async throws -> [TranscriptSegment] {
        let pieces = Self.pieces(of: segments)
        var corrected = segments
        var answers: [Int: Result<[TextFix], Error>] = [:]
        await progress(0, pieces.count)

        try await withThrowingTaskGroup(of: (Int, Result<[TextFix], Error>).self) { group in
            var next = 0
            var done = 0
            func start() {
                guard next < pieces.count else { return }
                let index = next
                let text = segments[pieces[index]].map(\.text).joined(separator: " ")
                let user = CorrectionPrompt.user(slides: slides, glossary: glossary, transcript: text)
                next += 1
                group.addTask {
                    do {
                        let reply = try await backend.reply(system: CorrectionPrompt.system, user: user)
                        return (index, .success(try CorrectionPrompt.fixes(inReply: reply)))
                    } catch {
                        try Task.checkCancellation()
                        if error is CancellationError { throw error }
                        return (index, .failure(error))
                    }
                }
            }
            for _ in 0..<LectureConfiguration.correctionRequestsAtOnce { start() }
            while let (index, answer) = try await group.next() {
                answers[index] = answer
                done += 1
                await progress(done, pieces.count)
                start()
            }
        }

        for (index, range) in pieces.enumerated() {
            switch answers[index] {
            case .success(let fixes):
                for fix in fixes {
                    var used = false
                    if fix.isWordSwap {
                        for position in range where corrected[position].text.contains(fix.from) {
                            let segment = corrected[position]
                            corrected[position] = segment.replacingText(
                                segment.text.replacingOccurrences(of: fix.from, with: fix.to)
                            )
                            log.applied.append(AppliedFix(from: fix.from, to: fix.to, at: segment.start))
                            used = true
                        }
                    }
                    if !used { log.rejected.append(fix) }
                }
            case .failure(let error):
                let message = error.localizedDescription
                if !log.failures.contains(message) { log.failures.append(message) }
            case nil:
                break
            }
        }
        return corrected
    }

    /// Runs of segments of about `correctionPieceCharacters` each, so a request stays small.
    static func pieces(of segments: [TranscriptSegment]) -> [Range<Int>] {
        var pieces: [Range<Int>] = []
        var start = 0
        var length = 0
        for (index, segment) in segments.enumerated() {
            if length > 0, length + segment.text.count > LectureConfiguration.correctionPieceCharacters {
                pieces.append(start..<index)
                start = index
                length = 0
            }
            length += segment.text.count
        }
        if start < segments.count { pieces.append(start..<segments.count) }
        return pieces
    }
}

public enum SlideText {
    /// Page texts joined into one, without the lines that repeat on most pages (headers, footers, notices).
    public static func joined(pages: [String]) -> String {
        let lines = pages.map { page in
            page.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        var pagesWithLine: [String: Int] = [:]
        for page in lines {
            for line in Set(page) { pagesWithLine[line, default: 0] += 1 }
        }
        let repeated = pages.count >= 4
            ? Set(pagesWithLine.filter { $0.value * 2 > pages.count }.keys) : []
        let text = lines.map { $0.filter { !repeated.contains($0) }.joined(separator: "\n") }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return String(text.prefix(LectureConfiguration.slideCharacters))
    }
}

public enum SlideMatch {
    /// The slide file for a lecture: one named like the recording, or the only one that carries
    /// the course name and ends with the same week and lecture numbers ("…마케팅관리론1-2.pdf").
    public static func pick(_ names: [String], for lecture: URL) -> String? {
        let recording = lecture.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
        func stem(_ name: String) -> String {
            URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
        }
        if let same = names.first(where: { stem($0) == recording }) { return same }
        guard let parts = LectureFilename.parts(in: lecture) else { return nil }
        let matches = names.filter { name in
            let stem = stem(name)
            guard let course = stem.range(of: parts.course) else { return false }
            let numbers = stem.replacingCharacters(in: course, with: " ")
                .split(whereSeparator: { !$0.isASCII || !$0.isNumber }).compactMap { Int($0) }
            return numbers.suffix(2) == [parts.week, parts.lecture]
        }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The slides whose own vocabulary shows up most in a transcript, when one set clearly stands out.
    /// Only words that few of the other slides use are counted, so the course's everyday terms do not decide it.
    public static func pick(_ slides: [String: String], matching transcript: String) -> String? {
        func words(_ text: String) -> Set<String> {
            Set(text.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 2 })
        }
        let vocabularies = slides.mapValues(words)
        var slidesWithWord: [String: Int] = [:]
        for vocabulary in vocabularies.values {
            for word in vocabulary { slidesWithWord[word, default: 0] += 1 }
        }
        let common = max(1, slides.count / 4)
        // Spoken words carry endings the slides do not, so a slide word counts wherever it appears.
        let spoken = transcript.filter { !$0.isWhitespace }
        let scores = vocabularies.compactMap { name, vocabulary -> (name: String, score: Double)? in
            let own = vocabulary.filter { slidesWithWord[$0, default: 0] <= common }
            guard own.count >= LectureConfiguration.slideMatchMinimumWords else { return nil }
            return (name, Double(own.filter { spoken.contains($0) }.count) / Double(own.count))
        }.sorted { ($0.score, $1.name) > ($1.score, $0.name) }
        guard let best = scores.first, best.score >= LectureConfiguration.slideMatchShare else { return nil }
        if scores.count > 1, best.score < scores[1].score * LectureConfiguration.slideMatchLead { return nil }
        return best.name
    }
}
