import AppKit
import Foundation
import PDFKit
import Vision
import WhisperCore

/// Who fixes mis-heard words after transcription.
enum CorrectionMethod: String, CaseIterable, Identifiable {
    case off
    case claudeAPI
    case openAIAPI
    case claudeCLI
    case codexCLI

    var id: String { rawValue }

    var name: String {
        switch self {
        case .off: return String(localized: "끔")
        case .claudeAPI: return "Claude API"
        case .openAIAPI: return "ChatGPT API"
        case .claudeCLI: return "Claude Code"
        case .codexCLI: return "Codex"
        }
    }

    var note: String {
        switch self {
        case .off: return String(localized: "전사한 그대로 저장")
        case .claudeAPI, .openAIAPI: return String(localized: "API 키로 사용 · 쓴 만큼 요금")
        case .claudeCLI: return String(localized: "이 맥에 설치된 claude 명령 · 구독으로 사용")
        case .codexCLI: return String(localized: "이 맥에 설치된 codex 명령 · 구독으로 사용")
        }
    }

    /// Models tried on real lectures, offered so nobody has to type an id.
    var suggestedModels: [(id: String, label: String)] {
        switch self {
        case .claudeAPI:
            return [("claude-haiku-5-5", String(localized: "claude-haiku-5-5 · 가장 쌈, 기본")), ("claude-sonnet-5-5", "claude-sonnet-5-5"),
                    ("claude-opus-5-5", String(localized: "claude-opus-5-5 · 가장 많이 고침"))]
        case .openAIAPI:
            return [("gpt-6.2-sol", String(localized: "gpt-6.2-sol · 기본")), ("gpt-6-luna", "gpt-6-luna")]
        case .claudeCLI:
            return [("haiku", String(localized: "haiku · 기본")), ("sonnet", "sonnet"), ("opus", "opus")]
        case .off, .codexCLI:
            return []
        }
    }

    var usesKey: Bool { self == .claudeAPI || self == .openAIAPI }

    /// The installed command this method runs, if it runs one.
    var command: String? {
        switch self {
        case .claudeCLI: return "claude"
        case .codexCLI: return "codex"
        default: return nil
        }
    }

    var defaultModel: String {
        switch self {
        case .claudeAPI: return "claude-haiku-5-5"
        case .openAIAPI: return "gpt-6.2-sol"
        case .claudeCLI: return "haiku"
        case .off, .codexCLI: return ""
        }
    }
}

/// API keys, kept in a file only the user can read.
struct KeyStore {
    let url: URL

    func key(for method: CorrectionMethod) -> String {
        all()[method.rawValue] ?? ""
    }

    func save(_ key: String, for method: CorrectionMethod) throws {
        var keys = all()
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        keys[method.rawValue] = trimmed.isEmpty ? nil : trimmed
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(keys).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func all() -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
}

enum BackendError: LocalizedError {
    case missingKey
    case missingCommand(String)
    case service(String)
    case refused
    case command(String)

    var errorDescription: String? {
        switch self {
        case .missingKey: return String(localized: "API 키가 없습니다.")
        case .missingCommand(let name): return String(localized: "\(name) 명령을 찾을 수 없습니다.")
        case .service(let message): return message
        case .refused: return String(localized: "서비스가 요청을 거절했습니다.")
        case .command(let message): return message.isEmpty ? String(localized: "명령이 실패했습니다.") : message
        }
    }
}

enum CorrectionBackends {
    static func make(_ method: CorrectionMethod, model: String, key: String) throws -> (any CorrectionBackend)? {
        let model = model.trimmingCharacters(in: .whitespaces)
        switch method {
        case .off:
            return nil
        case .claudeAPI:
            guard !key.isEmpty else { throw BackendError.missingKey }
            return ClaudeService(key: key, model: model.isEmpty ? method.defaultModel : model)
        case .openAIAPI:
            guard !key.isEmpty else { throw BackendError.missingKey }
            return ChatGPTService(key: key, model: model.isEmpty ? method.defaultModel : model)
        case .claudeCLI, .codexCLI:
            let name = method.command ?? ""
            guard let executable = InstalledCommand.find(name) else { throw BackendError.missingCommand(name) }
            return InstalledCommand(executable: executable, isCodex: method == .codexCLI, model: model)
        }
    }

    fileprivate static func post(_ url: String, headers: [String: String], body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (object["error"] as? [String: Any])?["message"] as? String
            throw BackendError.service(message ?? String(localized: "요청이 실패했습니다 (\(status))."))
        }
        return object
    }
}

private struct ClaudeService: CorrectionBackend {
    let key: String
    let model: String

    func reply(system: String, user: String) async throws -> String {
        let answer = try await CorrectionBackends.post(
            "https://api.anthropic.com/v1/messages",
            headers: ["x-api-key": key, "anthropic-version": "2023-06-01"],
            // Room for the model's thinking as well as the short answer.
            body: ["model": model, "max_tokens": 16_000, "system": system,
                   "messages": [["role": "user", "content": user]]]
        )
        if answer["stop_reason"] as? String == "refusal" { throw BackendError.refused }
        let blocks = answer["content"] as? [[String: Any]] ?? []
        return blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
    }
}

private struct ChatGPTService: CorrectionBackend {
    let key: String
    let model: String

    func reply(system: String, user: String) async throws -> String {
        let answer = try await CorrectionBackends.post(
            "https://api.openai.com/v1/chat/completions",
            headers: ["Authorization": "Bearer " + key],
            body: ["model": model, "response_format": ["type": "json_object"],
                   "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        )
        let message = (answer["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        return message?["content"] as? String ?? ""
    }
}

/// A subscription's own command-line tool, run once per request with no tools and nothing saved.
struct InstalledCommand: CorrectionBackend {
    let executable: URL
    let isCodex: Bool
    let model: String

    private static let folders = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin",
                                  NSHomeDirectory() + "/.claude/local", NSHomeDirectory() + "/bin"]
    private static let secondsAllowed = 300.0

    static func find(_ name: String) -> URL? {
        folders.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func reply(system: String, user: String) async throws -> String {
        // An empty folder of its own, so the tool picks up no project files or instructions.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhisperMac-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let answerFile = folder.appendingPathComponent("answer.txt")
        var arguments: [String]
        var input = user
        if isCodex {
            arguments = ["exec", "--skip-git-repo-check", "-s", "read-only", "--ephemeral", "--color", "never",
                         "-o", answerFile.path]
            if !model.isEmpty { arguments += ["-m", model] }
            arguments.append("-")
            input = system + "\n\n" + user
        } else {
            arguments = ["-p", "--tools", "", "--system-prompt", system, "--no-session-persistence",
                         "--strict-mcp-config", "--disable-slash-commands"]
            if !model.isEmpty { arguments += ["--model", model] }
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        // Apps started from Finder get a bare PATH; the tools need their own folder and node on it.
        environment["PATH"] = (Self.folders + [environment["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        process.environment = environment
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        let result: (status: Int32, output: Data, error: Data) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global().async {
                    do { try process.run() } catch {
                        continuation.resume(throwing: error)
                        return
                    }
                    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + Self.secondsAllowed, execute: timeout)
                    // Each pipe on its own thread, so a full pipe cannot stall the other two.
                    let reading = DispatchGroup()
                    var errorData = Data()
                    DispatchQueue.global().async(group: reading) {
                        errorData = stderr.fileHandleForReading.readDataToEndOfFile()
                    }
                    DispatchQueue.global().async {
                        try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                        try? stdin.fileHandleForWriting.close()
                    }
                    let output = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    reading.wait()
                    timeout.cancel()
                    continuation.resume(returning: (process.terminationStatus, output, errorData))
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }

        try Task.checkCancellation()
        guard result.status == 0 else {
            let message = String(decoding: result.error.isEmpty ? result.output : result.error, as: UTF8.self)
            throw BackendError.command(String(message.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)))
        }
        if isCodex { return try String(contentsOf: answerFile, encoding: .utf8) }
        return String(decoding: result.output, as: UTF8.self)
    }
}

/// Which slides go with a lecture.
enum SlideChoice: Hashable {
    /// The stored PDF whose name matches the recording, if exactly one does.
    case automatic
    case none
    case named(String)
}

/// Slide PDFs the user has added, kept with the app's other files next to the text read from them.
struct SlideLibrary: Sendable {
    let folder: URL

    func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.lowercased().hasSuffix(".pdf") }
            .map(\.precomposedStringWithCanonicalMapping)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Copies a PDF in under its own name, replacing one of the same name.
    func add(_ url: URL) throws -> String {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = url.lastPathComponent.precomposedStringWithCanonicalMapping
        try? files.removeItem(at: file(name))
        try? files.removeItem(at: textFile(name))
        try files.copyItem(at: url, to: file(name))
        return name
    }

    func remove(_ name: String) {
        try? FileManager.default.removeItem(at: file(name))
        try? FileManager.default.removeItem(at: textFile(name))
    }

    func hasText(_ name: String) -> Bool { FileManager.default.fileExists(atPath: textFile(name).path) }

    /// The slides' text. Slides are usually pictures, so every page is read with OCR the first time
    /// and the result is kept, since that takes a while.
    func text(of name: String) async -> String? {
        await withCheckedContinuation { continuation in
            Self.reading.async { continuation.resume(returning: read(name)) }
        }
    }

    /// One PDF at a time, off the threads Swift's tasks share: reading blocks for seconds per file,
    /// and many at once would leave no thread for transcription to run on.
    private static let reading = DispatchQueue(label: "WhisperMac.slides", qos: .utility)

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    private func textFile(_ name: String) -> URL { folder.appendingPathComponent(name + ".txt") }

    private func read(_ name: String) -> String? {
        if let text = try? String(contentsOf: textFile(name), encoding: .utf8), !text.isEmpty { return text }
        guard let document = PDFDocument(url: file(name)) else { return nil }
        var pages: [String] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .mediaBox)
            let image = page.thumbnail(of: CGSize(width: box.width * 2, height: box.height * 2), for: .mediaBox)
            guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["ko-KR", "en-US"]
            request.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: picture).perform([request])
            pages.append((request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n"))
        }
        let text = SlideText.joined(pages: pages)
        guard !text.isEmpty else { return nil }
        try? text.write(to: textFile(name), atomically: true, encoding: .utf8)
        return text
    }
}
