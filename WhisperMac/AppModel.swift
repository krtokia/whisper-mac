import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import WhisperCore

enum JobStatus: Equatable {
    case waiting
    case model(ModelPreparation)
    case transcribing(Int, Int)
    case verifying(Int, Int)
    case correcting(Int, Int)
    case saving
    case completed(warning: String?)
    case failed(String)
    case cancelling
    case cancelled

    var label: String {
        switch self {
        case .waiting: return String(localized: "대기")
        case .model(.downloading(let fraction)):
            return String(localized: "모델 받는 중") + (fraction.map { " \(Int($0 * 100))%" } ?? "")
        case .model(.loading): return String(localized: "모델 불러오는 중")
        case .transcribing(let current, let total): return String(localized: "전사 중 · \(total)구간 중 \(current)번째")
        case .verifying(let current, let total): return String(localized: "다시 듣는 중 · \(total)구간 중 \(current)번째")
        case .correcting(_, 0): return String(localized: "낱말 교정 준비 중")
        case .correcting(let done, let total): return String(localized: "낱말 교정 중 · \(total)조각 중 \(done)개 끝남")
        case .saving: return String(localized: "저장 중")
        case .completed(nil): return String(localized: "완료")
        case .completed(.some): return String(localized: "완료 · 확인 필요")
        case .failed: return String(localized: "실패")
        case .cancelling: return String(localized: "취소 중")
        case .cancelled: return String(localized: "취소됨")
        }
    }

    var detail: String? {
        switch self {
        case .failed(let error), .completed(.some(let error)): return error
        default: return nil
        }
    }

    var canCancel: Bool {
        switch self {
        case .waiting, .model, .transcribing, .verifying, .correcting: return true
        default: return false
        }
    }

    var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }

    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    /// True until correction begins, while the slides for the lecture can still be changed.
    var canChooseSlides: Bool {
        switch self {
        case .waiting, .model, .transcribing, .verifying: return true
        default: return false
        }
    }

    var canRetry: Bool { isFailure || self == .cancelled }

    var isFinished: Bool { isCompleted || canRetry }

    var isWorking: Bool { !isFinished && self != .waiting }

    /// How far along the current step is, when that is known.
    var fraction: Double? {
        switch self {
        case .model(.downloading(let fraction)): return fraction
        case .transcribing(let current, let total), .verifying(let current, let total):
            return total > 0 ? Double(current - 1) / Double(total) : nil
        case .correcting(let done, let total): return total > 0 ? Double(done) / Double(total) : nil
        default: return nil
        }
    }

    var shouldRestore: Bool {
        switch self {
        case .waiting, .model, .transcribing, .verifying, .correcting, .saving: return true
        default: return false
        }
    }
}

enum ModelState: Equatable {
    case missing
    case downloading(Double?)
    case ready
}

/// How much disk the app's own folder takes, by kind of file.
struct StorageUsage: Equatable {
    var results: Int64 = 0
    var slides: Int64 = 0
    var models: Int64 = 0
    /// Files in the model folder that no current model uses, left by earlier versions of the app.
    var leftovers: Int64 = 0

    static func text(_ bytes: Int64) -> String {
        bytes == 0 ? String(localized: "없음") : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum StorageKind: String, Identifiable {
    case results, slides, leftovers
    var id: String { rawValue }
}

/// One phrase as every language of the app writes it, so a note saved in one language is still understood
/// after the Mac's language changes.
enum Wording {
    static func all(_ key: String.LocalizationValue) -> [String] {
        let bundles = Bundle.main.localizations.compactMap { language in
            Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
        }
        return Array(Set(bundles.map { String(localized: key, bundle: $0) } + [String(localized: key)]))
    }
}

/// How far a result's text was corrected, as the traffic light shown beside it.
enum CorrectionLevel {
    /// Corrected against the lecture's slides.
    case full
    /// Corrected from context alone, or only in part.
    case partial(String)
    /// Not corrected.
    case none(String)

    init?(note: String?) {
        guard let note else { return nil }
        func says(_ key: String.LocalizationValue) -> Bool { Wording.all(key).contains { note.contains($0) } }
        func starts(_ key: String.LocalizationValue) -> Bool { Wording.all(key).contains { note.hasPrefix($0) } }
        if starts("안 함") { self = .none(String(localized: "교정 안 함")) }
        else if starts("하지 못함") { self = .none(String(localized: "교정하지 못함")) }
        else if says("일부는 하지 못함") { self = .partial(String(localized: "일부만 교정")) }
        else if says("교안 없이 문맥만으로") { self = .partial(String(localized: "교안 없이 교정")) }
        else { self = .full }
    }

    var color: Color {
        switch self {
        case .full: return .green
        case .partial: return .orange
        case .none: return .red
        }
    }

    /// What is missing; nothing when the result is fully corrected.
    var caption: String? {
        switch self {
        case .full: return nil
        case .partial(let text), .none(let text): return text
        }
    }
}

struct Job: Identifiable {
    let id = UUID()
    let url: URL
    var status: JobStatus = .waiting
    /// What the finished lecture's correction did, for the queue.
    var outcome: String?
    var slide: SlideChoice = .automatic
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var jobs: [Job] = []
    @Published private(set) var results: [String] = []
    @Published private(set) var resultNotes: [String: String] = [:]
    @Published private(set) var glossaryCourses: [String] = []
    @Published var message: String?
    @Published private(set) var workingWithResults = false
    @Published private(set) var modelStates: [SpeechModel: ModelState] = [:]
    @Published var model: SpeechModel {
        didSet {
            defaults.set(model.rawValue, forKey: Self.modelKey)
        }
    }
    @Published var copyFolder: URL? {
        didSet { defaults.set(copyFolder, forKey: Self.copyKey) }
    }

    @Published var correctionMethod: CorrectionMethod {
        didSet { defaults.set(correctionMethod.rawValue, forKey: Self.correctionKey) }
    }
    @Published private(set) var storage = StorageUsage()
    @Published private(set) var slideNames: [String] = []
    /// Slides whose pages are being read right now.
    @Published private(set) var slidesBeingRead: Set<String> = []

    private static let correctionKey = "correctionMethod"
    private static let correctionModelKey = "correctionModel."
    private let keys = KeyStore(url: AppModel.supportRoot.appendingPathComponent("keys.json"))
    private let slides = SlideLibrary(folder: AppModel.supportRoot.appendingPathComponent("slides", isDirectory: true))
    private static let queueKey = "pendingLectureURLs"
    private static let modelKey = "speechModel"
    private static let copyKey = "copyFolderURL"
    private static let supportRoot = URL.applicationSupportDirectory.appendingPathComponent("WhisperMac", isDirectory: true)
    private let defaults = UserDefaults.standard
    private let library = LectureLibrary(root: AppModel.supportRoot)
    private static let models = ModelStore(folder: AppModel.supportRoot.appendingPathComponent("models", isDirectory: true))
    private let engine = WhisperEngine(models: AppModel.models)
    private var downloads: [SpeechModel: Task<Void, Never>] = [:]
    private var downloadErrors: [SpeechModel: String] = [:]
    @Published private var runningModel: SpeechModel?
    private let notifications = CompletionNotifications()
    private var activeJob: UUID?
    private var activeTask: Task<Void, Never>?
    private var activated = false

    init() {
        model = defaults.string(forKey: Self.modelKey).flatMap(SpeechModel.init(rawValue:)) ?? .turbo
        copyFolder = defaults.url(forKey: Self.copyKey)
        correctionMethod = defaults.string(forKey: Self.correctionKey).flatMap(CorrectionMethod.init(rawValue:)) ?? .off
        if let pending = defaults.data(forKey: Self.queueKey),
           let urls = try? JSONDecoder().decode([URL].self, from: pending) {
            jobs = urls.map { Job(url: $0) }
        }
    }

    var knownCourses: [String] {
        let fromJobs = jobs.compactMap { LectureFilename.course(in: $0.url) }
        let fromResults = results.compactMap { name in
            LectureFilename.course(in: URL(fileURLWithPath: String(name.dropLast(4)) + ".mp3"))
        }
        return Set(glossaryCourses + fromJobs + fromResults).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    func activate() async {
        guard !activated else { return }
        activated = true
        do {
            try await library.prepareFolders()
            results = try await library.resultNames()
            resultNotes = await library.resultNotes()
            glossaryCourses = try await library.glossaryCourses()
        } catch {
            message = error.localizedDescription
        }
        slideNames = slides.names()
        slideNames.forEach(readSlide)
        if !jobs.isEmpty { notifications.requestPermission() }
        refreshModelStates()
        // A fresh install has no model at all, so the chosen one starts arriving right away.
        if !modelStates.values.contains(.ready) { download(model) }
        startNext()
    }

    @discardableResult
    func enqueue(_ urls: [URL]) -> Bool {
        let files = urls.filter { $0.isFileURL && !$0.hasDirectoryPath }
        let audio = files.filter { $0.pathExtension.lowercased() == "mp3" }
        let documents = files.filter { $0.pathExtension.lowercased() == "pdf" }
        // Slides dropped along with recordings are stored first, so the recordings can be matched to them.
        addSlides(documents)
        guard !audio.isEmpty else {
            if documents.isEmpty { message = String(localized: "강의 MP3 나 교안 PDF 를 넣어 주세요.") }
            return !documents.isEmpty
        }
        jobs.append(contentsOf: audio.map { Job(url: $0.standardizedFileURL) })
        persistQueue()
        notifications.requestPermission()
        startNext()
        return true
    }

    func addSlides(_ urls: [URL]) {
        for url in urls where url.pathExtension.lowercased() == "pdf" {
            do {
                readSlide(try slides.add(url))
            } catch {
                message = error.localizedDescription
            }
        }
        slideNames = slides.names()
    }

    var storageFolder: URL { Self.supportRoot }

    func refreshStorage() async {
        let root = Self.supportRoot
        let models = Self.models.folder
        let known = Set(SpeechModel.allCases.map(\.fileName) + [SpeechDetector.fileName])
        storage = await Task.detached {
            func size(_ url: URL) -> Int64 {
                let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey]
                if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
                    return Int64(values.totalFileAllocatedSize ?? 0)
                }
                guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else { return 0 }
                var total: Int64 = 0
                for case let file as URL in walker {
                    total += Int64((try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0)
                }
                return total
            }
            var usage = StorageUsage()
            usage.results = ["results", "raw", "reports"].map { size(root.appendingPathComponent($0)) }.reduce(0, +)
            usage.slides = size(root.appendingPathComponent("slides"))
            for item in (try? FileManager.default.contentsOfDirectory(at: models, includingPropertiesForKeys: nil)) ?? [] {
                if known.contains(item.lastPathComponent) { usage.models += size(item) } else { usage.leftovers += size(item) }
            }
            return usage
        }.value
    }

    func clearStorage(_ kind: StorageKind) async {
        switch kind {
        case .results:
            await delete(nil)
        case .slides:
            slides.names().forEach(slides.remove)
            slideNames = slides.names()
        case .leftovers:
            let known = Set(SpeechModel.allCases.map(\.fileName) + [SpeechDetector.fileName])
            for item in (try? FileManager.default.contentsOfDirectory(at: Self.models.folder, includingPropertiesForKeys: nil)) ?? []
            where !known.contains(item.lastPathComponent) {
                do { try FileManager.default.removeItem(at: item) }
                catch { message = error.localizedDescription }
            }
        }
        await refreshStorage()
    }

    /// Reads a stored PDF's pages now, so a lecture does not have to wait for it later.
    private func readSlide(_ name: String) {
        guard !slidesBeingRead.contains(name), !slides.hasText(name) else { return }
        slidesBeingRead.insert(name)
        Task {
            if await slides.text(of: name) == nil { message = String(localized: "\(name) 에서 글자를 읽지 못했습니다.") }
            slidesBeingRead.remove(name)
        }
    }

    func removeSlide(_ name: String) {
        slides.remove(name)
        slideNames = slides.names()
    }

    func isSlideRead(_ name: String) -> Bool { !slidesBeingRead.contains(name) && slides.hasText(name) }

    /// The stored slides a lecture will be corrected with.
    func slideName(for job: Job) -> String? {
        switch job.slide {
        case .automatic: return SlideMatch.pick(slideNames, for: job.url)
        case .none: return nil
        case .named(let name): return slideNames.contains(name) ? name : nil
        }
    }

    func setSlide(_ choice: SlideChoice, for id: UUID) {
        if let index = jobs.firstIndex(where: { $0.id == id }) { jobs[index].slide = choice }
    }

    func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].status.canCancel else { return }
        if activeJob == id {
            jobs[index].status = .cancelling
            activeTask?.cancel()
        } else {
            jobs[index].status = .cancelled
        }
        persistQueue()
    }

    /// Puts a failed or cancelled lecture back in line.
    func retry(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].status.canRetry else { return }
        jobs[index].status = .waiting
        persistQueue()
        startNext()
    }

    /// True while a lecture is being transcribed or corrected.
    var isWorking: Bool { jobs.contains { $0.status.isWorking } }

    /// Asks for lectures and slides to add; with `slidesOnly`, slide PDFs alone.
    func chooseFiles(slidesOnly: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = slidesOnly ? [.pdf] : [.mp3, .pdf]
        panel.message = slidesOnly ? String(localized: "넣을 교안 PDF 를 고르세요") : String(localized: "전사할 강의 MP3 와 교안 PDF 를 고르세요")
        panel.prompt = String(localized: "추가")
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                if slidesOnly { self?.addSlides(urls) } else { self?.enqueue(urls) }
            }
        }
    }

    func openResultsFolder() {
        NSWorkspace.shared.open(Self.supportRoot.appendingPathComponent("results", isDirectory: true))
    }

    func clearFinished() {
        jobs.removeAll { $0.status.isFinished }
    }

    func openResult(for lecture: URL) { openResult(LectureFilename.resultName(for: lecture)) }

    func openResult(_ name: String) {
        if !NSWorkspace.shared.open(resultURL(name)) { message = String(localized: "결과 파일을 열 수 없습니다.") }
    }

    func revealResults(_ names: Set<String>) {
        NSWorkspace.shared.activateFileViewerSelecting(names.sorted().map(resultURL))
    }

    private func resultURL(_ name: String) -> URL {
        Self.supportRoot.appendingPathComponent("results", isDirectory: true).appendingPathComponent(name)
    }

    func export(_ selection: Set<String>, to url: URL) async {
        guard !selection.isEmpty, !workingWithResults else { return }
        workingWithResults = true
        defer { workingWithResults = false }
        do { try await library.export(selection, to: url) }
        catch { message = error.localizedDescription }
    }

    func delete(_ selection: Set<String>?) async {
        guard !workingWithResults else { return }
        workingWithResults = true
        defer { workingWithResults = false }
        do { try await library.delete(selection) }
        catch { message = error.localizedDescription }
        await refreshResults()
    }

    func loadGlossary(_ course: String) async throws -> String {
        try await library.glossary(for: course).fileText
    }

    func saveGlossary(_ text: String, course: String) async throws {
        try await library.prepareFolders()
        try await library.saveGlossary(text, course: course)
        glossaryCourses = try await library.glossaryCourses()
    }

    func correctionModel(for method: CorrectionMethod) -> String {
        defaults.string(forKey: Self.correctionModelKey + method.rawValue) ?? ""
    }

    func setCorrectionModel(_ model: String, for method: CorrectionMethod) {
        objectWillChange.send()
        defaults.set(model, forKey: Self.correctionModelKey + method.rawValue)
    }

    func correctionKey(for method: CorrectionMethod) -> String {
        keys.key(for: method)
    }

    func setCorrectionKey(_ key: String, for method: CorrectionMethod) {
        objectWillChange.send()
        do { try keys.save(key, for: method) }
        catch { message = error.localizedDescription }
    }

    /// True while a lecture is being transcribed with the model, when it can be neither removed nor stopped.
    func isInUse(_ model: SpeechModel) -> Bool { runningModel == model }

    func downloadModel(_ model: SpeechModel) { download(model) }

    func cancelDownload(_ model: SpeechModel) {
        guard !isInUse(model) else { return }
        downloads[model]?.cancel()
    }

    func deleteModel(_ model: SpeechModel) {
        guard modelStates[model] == .ready, !isInUse(model) else { return }
        do { try FileManager.default.removeItem(at: Self.models.file(for: model)) }
        catch { message = error.localizedDescription }
        refreshModelStates()
    }

    private func refreshModelStates() {
        for model in SpeechModel.allCases where downloads[model] == nil {
            modelStates[model] = Self.models.has(model) ? .ready : .missing
        }
    }

    private func download(_ model: SpeechModel) {
        guard downloads[model] == nil, !Self.models.has(model) else { return }
        downloadErrors[model] = nil
        modelStates[model] = .downloading(nil)
        downloads[model] = Task {
            do {
                try await Self.models.download(model) { [weak self] fraction in
                    Task { @MainActor in self?.noteDownload(model, fraction) }
                }
            } catch {
                if !(error is CancellationError) {
                    downloadErrors[model] = error.localizedDescription
                    // A waiting lecture reports the failure itself.
                    if runningModel != model { message = String(localized: "모델을 받지 못했습니다: \(error.localizedDescription)") }
                }
            }
            downloads[model] = nil
            refreshModelStates()
        }
    }

    private func noteDownload(_ model: SpeechModel, _ fraction: Double) {
        guard downloads[model] != nil else { return }
        // Progress arrives many times a second; the screen only needs whole percents.
        if case .downloading(let shown?) = modelStates[model], Int(shown * 100) == Int(fraction * 100) { return }
        modelStates[model] = .downloading(fraction)
        if runningModel == model, let id = activeJob,
           jobs.first(where: { $0.id == id })?.status.isDownloading == true {
            updateRunning(id, status: .model(.downloading(fraction)))
        }
    }

    /// Waits for a model that is still on its way, starting the download if nobody has.
    private func waitForModel(_ model: SpeechModel, job: UUID) async throws {
        refreshModelStates()
        guard modelStates[model] != .ready else { return }
        download(model)
        updateRunning(job, status: .model(.downloading(nil)))
        while modelStates[model] != .ready {
            try Task.checkCancellation()
            if downloads[model] == nil, !Self.models.has(model) {
                throw ModelError(message: downloadErrors[model] ?? String(localized: "모델을 받지 못했습니다."))
            }
            try await Task.sleep(for: .milliseconds(300))
        }
    }

    private func startNext() {
        guard activated, activeJob == nil,
              let index = jobs.firstIndex(where: { $0.status == .waiting }) else { return }
        let job = jobs[index]
        let selectedModel = model
        let selectedCopyFolder = copyFolder
        activeJob = job.id
        jobs[index].status = .model(.loading)
        activeTask = Task {
            await run(job, model: selectedModel, copyFolder: selectedCopyFolder)
            await engine.clearAudio()
            activeJob = nil
            activeTask = nil
            persistQueue()
            startNext()
        }
    }

    private func run(_ job: Job, model: SpeechModel, copyFolder: URL?) async {
        let sourceAccess = job.url.startAccessingSecurityScopedResource()
        let copyAccess = copyFolder?.startAccessingSecurityScopedResource() ?? false
        defer {
            if sourceAccess { job.url.stopAccessingSecurityScopedResource() }
            if copyAccess { copyFolder?.stopAccessingSecurityScopedResource() }
        }

        // Without this macOS slows the app to about half speed while its window is in the background.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "강의 전사")
        defer {
            ProcessInfo.processInfo.endActivity(activity)
            runningModel = nil
            // A model that would not load has been removed, which the settings should show.
            refreshModelStates()
        }

        do {
            try Task.checkCancellation()
            let duration = try await engine.duration(of: job.url)
            let glossary = try await library.glossary(for: LectureFilename.course(in: job.url))
            runningModel = model
            try await waitForModel(model, job: job.id)
            updateRunning(job.id, status: .model(.loading))
            try await engine.prepare(model: model)
            var output = try await LecturePipeline(decoder: engine).run(
                audioURL: job.url, duration: duration, glossary: glossary
            ) { [weak self] progress in
                switch progress {
                case .transcribing(let current, let total):
                    await self?.updateRunning(job.id, status: .transcribing(current, total))
                case .verifying(let current, let total):
                    await self?.updateRunning(job.id, status: .verifying(current, total))
                }
            }

            try Task.checkCancellation()
            let correction = try await correct(&output, job: job, glossary: glossary)

            try Task.checkCancellation()
            updateRunning(job.id, status: .saving)
            let note = correctionNote(correction)
            let copyError = try await library.save(
                output, correction: correction, note: LectureLibrary.noteLine(note), for: job.url, copyFolder: copyFolder
            )
            let warnings = [
                correction?.failures.first.map {
                    correction?.failedEntirely == true
                        ? String(localized: "낱말 교정을 하지 못해 전사한 그대로 저장했습니다. 설정의 낱말 교정을 확인해 주세요. (\($0))")
                        : String(localized: "낱말 교정을 일부 하지 못해 그 부분은 전사한 그대로 저장했습니다. 설정의 낱말 교정을 확인해 주세요. (\($0))")
                },
                copyError.map { String(localized: "폴더 복사 실패: \($0)") }
            ].compactMap { $0 }
            if correction != nil, let index = jobs.firstIndex(where: { $0.id == job.id }) {
                jobs[index].outcome = String(localized: "낱말 교정 \(note)")
            }
            setStatus(job.id, .completed(warning: warnings.isEmpty ? nil : warnings.joined(separator: "\n")))
            persistQueue()
            await refreshResults()
            notifications.sendCompletion(for: job.url.lastPathComponent, id: job.id, needsAttention: !warnings.isEmpty)
        } catch {
            setStatus(job.id, Task.isCancelled || error is CancellationError ? .cancelled : .failed(error.localizedDescription))
        }
    }

    /// How the transcript was corrected, in one line: written at the top of the result and shown in the queue.
    private func correctionNote(_ log: CorrectionLog?) -> String {
        guard let log else { return String(localized: "안 함") }
        if log.failedEntirely { return String(localized: "하지 못함") }
        let method = CorrectionMethod(rawValue: log.method)?.name ?? log.method
        return [
            method,
            log.slides.map { String(localized: "교안 \(String($0.dropLast(4)))") } ?? String(localized: "교안 없이 문맥만으로"),
            log.applied.isEmpty ? String(localized: "고칠 곳 없음") : String(localized: "\(log.applied.count)곳 고침"),
            log.failures.isEmpty ? nil : String(localized: "일부는 하지 못함")
        ].compactMap { $0 }.joined(separator: " · ")
    }

    /// Fixes mis-heard words with the chosen assistant. Trouble reaching it never fails the lecture;
    /// the transcript stays as it was and the log says why.
    private func correct(_ output: inout LectureOutput, job: Job, glossary: Glossary) async throws -> CorrectionLog? {
        let method = correctionMethod
        guard method != .off else { return nil }
        var log = CorrectionLog(method: method.rawValue)
        do {
            guard let backend = try CorrectionBackends.make(
                method, model: correctionModel(for: method), key: keys.key(for: method)
            ) else { return nil }
            updateRunning(job.id, status: .correcting(0, 0))
            // The choice can still be changed while the lecture is being transcribed.
            let current = jobs.first(where: { $0.id == job.id })
            var name = current.flatMap(slideName)
            if name == nil, current?.slide == .automatic {
                // No file is named after the lecture, so look for the slides that talk about the same things.
                var texts: [String: String] = [:]
                for candidate in slideNames { texts[candidate] = await slides.text(of: candidate) }
                name = SlideMatch.pick(texts, matching: output.segments.map(\.text).joined(separator: " "))
            }
            let text = name == nil ? nil : await slides.text(of: name!)
            log.slides = text == nil ? nil : name
            let corrector = TranscriptCorrector(backend: backend, slides: text ?? "", glossary: glossary)
            let segments = try await corrector.correct(output.segments, log: &log) { [weak self] done, total in
                await self?.updateRunning(job.id, status: .correcting(done, total))
            }
            output = output.replacingSegments(segments)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            log.failures.append(error.localizedDescription)
        }
        return log
    }

    private func refreshResults() async {
        do { results = try await library.resultNames() }
        catch { message = error.localizedDescription }
        resultNotes = await library.resultNotes()
    }

    private func updateRunning(_ id: UUID, status: JobStatus) {
        guard activeJob == id, let index = jobs.firstIndex(where: { $0.id == id }),
              jobs[index].status != .cancelling else { return }
        jobs[index].status = status
    }

    private func setStatus(_ id: UUID, _ status: JobStatus) {
        if let index = jobs.firstIndex(where: { $0.id == id }) { jobs[index].status = status }
    }

    private func persistQueue() {
        let pending = jobs.filter { $0.status.shouldRestore }.map(\.url)
        if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: Self.queueKey) }
    }
}

private struct ModelError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private extension JobStatus {
    var isDownloading: Bool {
        if case .model(.downloading) = self { return true }
        return false
    }
}

@MainActor
private final class CompletionNotifications: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var requested = false

    override init() {
        super.init()
        center.delegate = self
    }

    func requestPermission() {
        guard !requested else { return }
        requested = true
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func sendCompletion(for name: String, id: UUID, needsAttention: Bool) {
        let content = UNMutableNotificationContent()
        content.title = needsAttention ? String(localized: "전사 완료 · 확인 필요") : String(localized: "전사 완료")
        content.body = name
        content.sound = .default
        center.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)) { _ in }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}
