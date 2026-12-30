import Foundation

public enum LectureFilename {
    public static func course(in url: URL) -> String? {
        guard url.pathExtension.lowercased() == "mp3" else { return nil }
        // macOS often stores Hangul file names decomposed (NFD); the pattern only matches composed text.
        let name = url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
        guard let suffix = name.range(of: #"_[0-9]{2}주차_[0-9]+강\z"#, options: .regularExpression),
              suffix.lowerBound != name.startIndex else { return nil }
        return String(name[..<suffix.lowerBound])
    }

    /// Course name, week and lecture number of a recording named "<과목>_<NN>주차_<N>강.mp3".
    public static func parts(in url: URL) -> (course: String, week: Int, lecture: Int)? {
        guard let course = course(in: url) else { return nil }
        let name = url.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
        let numbers = name.dropFirst(course.count).split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        return numbers.count == 2 ? (course, numbers[0], numbers[1]) : nil
    }

    public static func resultName(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent + ".txt"
    }
}

public struct Glossary: Sendable {
    public let terms: [String]

    public init(text: String) {
        var seen: Set<String> = []
        terms = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public var fileText: String { terms.isEmpty ? "" : terms.joined(separator: "\n") + "\n" }

    public func promptTokens(limit: Int, encode: (String) -> [Int]) -> [Int] {
        guard limit > 0 else { return [] }
        var prompt: [Int] = []
        for term in terms {
            let tokens = encode(prompt.isEmpty ? " " + term : ", " + term)
            prompt.append(contentsOf: tokens.prefix(limit - prompt.count))
            if prompt.count == limit { break }
        }
        return prompt
    }
}

public enum CharacterCountCheck {
    public static func keepsLength(
        original: String,
        proposed: String,
        tolerance: Double = LectureConfiguration.postProcessingCharacterTolerance
    ) -> Bool {
        let before = original.filter { !$0.isWhitespace }.count
        let after = proposed.filter { !$0.isWhitespace }.count
        if before == 0 { return after == 0 }
        return Double(abs(after - before)) / Double(before) <= tolerance
    }
}
