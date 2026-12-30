import Foundation
import WhisperCore

actor LectureLibrary {
    private let root: URL
    private let files = FileManager.default

    init(root: URL) {
        self.root = root
    }

    private var resultsFolder: URL { folder("results") }
    private var rawFolder: URL { folder("raw") }
    private var reportsFolder: URL { folder("reports") }
    private var glossaryFolder: URL { folder("glossary") }

    func prepareFolders() throws {
        for url in [resultsFolder, rawFolder, reportsFolder, glossaryFolder] {
            try files.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    func resultNames() throws -> [String] {
        try names(in: resultsFolder, extension: "txt")
    }

    /// The correction note on the first line of each result, for the ones that carry one.
    func resultNotes() -> [String: String] {
        var notes: [String: String] = [:]
        for name in (try? resultNames()) ?? [] {
            guard let handle = try? FileHandle(forReadingFrom: resultsFolder.appendingPathComponent(name)) else { continue }
            defer { try? handle.close() }
            let start = String(decoding: (try? handle.read(upToCount: 400)) ?? Data(), as: UTF8.self)
            if let line = start.components(separatedBy: .newlines).first, line.hasPrefix(Self.notePrefix) {
                notes[name] = String(line.dropFirst(Self.notePrefix.count))
            }
        }
        return notes
    }

    static let notePrefix = "※ 낱말 교정: "

    func glossaryCourses() throws -> [String] {
        try names(in: glossaryFolder, extension: "txt").map { String($0.dropLast(4)) }
    }

    func glossary(for course: String?) throws -> Glossary {
        guard let course else { return Glossary(text: "") }
        let url = try glossaryURL(course)
        guard files.fileExists(atPath: url.path) else { return Glossary(text: "") }
        return Glossary(text: try String(contentsOf: url, encoding: .utf8))
    }

    func saveGlossary(_ text: String, course: String) throws {
        let url = try glossaryURL(course)
        try Glossary(text: text).fileText.write(to: url, atomically: true, encoding: .utf8)
    }

    func save(
        _ output: LectureOutput, correction: CorrectionLog?, note: String, for inputURL: URL, copyFolder: URL?
    ) throws -> String? {
        try Task.checkCancellation()
        try prepareFolders()

        let name = LectureFilename.resultName(for: inputURL)
        let result = resultsFolder.appendingPathComponent(name)
        let raw = rawFolder.appendingPathComponent(name)
        let report = reportsFolder.appendingPathComponent(reportName(name))
        // The first line says how far the text can be trusted: corrected or not, and against which slides.
        let finalData = Data((note + "\n" + TranscriptFormat.text(output.segments)).utf8)
        let rawData = Data(TranscriptFormat.text(output.baselineSegments).utf8)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let reportData = try encoder.encode(QualityReport(
            source: inputURL.lastPathComponent, windows: output.windows, correction: correction
        ))
        let previousRaw = try existingData(at: raw)
        let previousReport = try existingData(at: report)

        do {
            try rawData.write(to: raw, options: .atomic)
            try reportData.write(to: report, options: .atomic)
            try finalData.write(to: result, options: .atomic)
        } catch {
            restore(previousRaw, at: raw)
            restore(previousReport, at: report)
            throw error
        }

        guard let copyFolder else { return nil }
        let target = copyFolder.appendingPathComponent(name)
        do {
            if target.standardizedFileURL != result.standardizedFileURL {
                try finalData.write(to: target, options: .atomic)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func export(_ selection: Set<String>, to destination: URL) throws {
        let scratch = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let contents = scratch.appendingPathComponent("files", isDirectory: true)
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: scratch) }

        for name in selection.sorted() {
            try files.copyItem(at: resultsFolder.appendingPathComponent(name),
                               to: contents.appendingPathComponent(name))
        }

        let archive = scratch.appendingPathComponent("archive.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", contents.path, archive.path]
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        let data = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw LibraryError.archive(String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try Data(contentsOf: archive).write(to: destination, options: .atomic)
    }

    func delete(_ selection: Set<String>?) throws {
        let targets: [URL]
        if let selection {
            targets = selection.sorted().flatMap { name in
                [resultsFolder.appendingPathComponent(name), rawFolder.appendingPathComponent(name),
                 reportsFolder.appendingPathComponent(reportName(name))]
            }
        } else {
            targets = try [(resultsFolder, "txt"), (rawFolder, "txt"), (reportsFolder, "json")]
                .flatMap { directory, ext in
                    try names(in: directory, extension: ext).map { directory.appendingPathComponent($0) }
                }
        }
        var firstError: Error?
        for url in targets where files.fileExists(atPath: url.path) {
            do { try files.removeItem(at: url) }
            catch { firstError = firstError ?? error }
        }
        if let firstError { throw firstError }
    }

    private func folder(_ name: String) -> URL { root.appendingPathComponent(name, isDirectory: true) }

    private func names(in directory: URL, extension ext: String) throws -> [String] {
        guard files.fileExists(atPath: directory.path) else { return [] }
        return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { url in
                guard url.pathExtension == ext else { return false }
                return try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func glossaryURL(_ course: String) throws -> URL {
        guard !course.isEmpty, course != ".", course != "..",
              !course.contains("/"), !course.contains("\0"), course.rangeOfCharacter(from: .newlines) == nil else {
            throw LibraryError.invalidCourse
        }
        return glossaryFolder.appendingPathComponent(course.precomposedStringWithCanonicalMapping + ".txt")
    }

    private func reportName(_ resultName: String) -> String { String(resultName.dropLast(4)) + ".json" }

    private func existingData(at url: URL) throws -> Data? {
        try files.fileExists(atPath: url.path) ? Data(contentsOf: url) : nil
    }

    private func restore(_ data: Data?, at url: URL) {
        if let data { try? data.write(to: url, options: .atomic) }
        else if files.fileExists(atPath: url.path) { try? files.removeItem(at: url) }
    }
}

private struct QualityReport: Encodable {
    let source: String
    let windows: [WindowReport]
    let correction: CorrectionLog?
}

private enum LibraryError: LocalizedError {
    case invalidCourse
    case archive(String)

    var errorDescription: String? {
        switch self {
        case .invalidCourse: return "과목 이름을 확인해 주세요."
        case .archive(let message): return message.isEmpty ? "ZIP 파일을 만들 수 없습니다." : message
        }
    }
}
