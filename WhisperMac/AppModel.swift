import Foundation
import SwiftUI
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
        case .waiting: return "대기"
        case .model(.downloading): return "모델 준비 중 · 다운로드"
        case .model(.loading): return "모델 준비 중 · 로딩"
        case .transcribing(let current, let total): return "전사 중 (창 \(current)/\(total))"
        case .verifying(let current, let total): return "재검증 중 (창 \(current)/\(total))"
        case .correcting(let done, let total): return "낱말 교정 중 (\(done)/\(total))"
        case .saving: return "저장 중"
        case .completed(nil): return "완료"
        case .completed(.some): return "완료 · 확인 필요"
        case .failed: return "실패"
        case .cancelling: return "취소 중"
        case .cancelled: return "취소됨"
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

struct Job: Identifiable {
    let id = UUID()
    let url: URL
    var status: JobStatus = .waiting
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var jobs: [Job] = []
    @Published private(set) var results: [String] = []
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
    @Published var slidesFolder: URL? {
        didSet { defaults.set(slidesFolder, forKey: Self.slidesKey) }
    }

    private static let correctionKey = "correctionMethod"
    private static let correctionModelKey = "correctionModel."
    private static let slidesKey = "slidesFolderURL"
    private let keys = KeyStore(url: AppModel.supportRoot.appendingPathComponent("keys.json"))
    private let slides = SlideLibrary(cache: AppModel.supportRoot.appendingPathComponent("slides", isDirectory: true))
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
        slidesFolder = defaults.url(forKey: Self.slidesKey)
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
            glossaryCourses = try await library.glossaryCourses()
        } catch {
            message = error.localizedDescription
        }
        if !jobs.isEmpty { notifications.requestPermission() }
        refreshModelStates()
        // A fresh install has no model at all, so the chosen one starts arriving right away.
        if !modelStates.values.contains(.ready) { download(model) }
        startNext()
    }

    @discardableResult
    func enqueue(_ urls: [URL]) -> Bool {
        let audio = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "mp3" && !$0.hasDirectoryPath }
        guard !audio.isEmpty else {
            message = "MP3 파일을 선택해 주세요."
            return false
        }
        jobs.append(contentsOf: audio.map { Job(url: $0.standardizedFileURL) })
        persistQueue()
        notifications.requestPermission()
        startNext()
        return true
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
                    if runningModel != model { message = "모델을 받지 못했습니다: \(error.localizedDescription)" }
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
                throw ModelError(message: downloadErrors[model] ?? "모델을 받지 못했습니다.")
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
            let copyError = try await library.save(output, correction: correction, for: job.url, copyFolder: copyFolder)
            let warnings = [
                correction?.failures.first.map { "낱말 교정을 \(correction?.failedEntirely == true ? "하지 못했습니다" : "일부 하지 못했습니다"): \($0)" },
                copyError.map { "폴더 복사 실패: \($0)" }
            ].compactMap { $0 }
            setStatus(job.id, .completed(warning: warnings.isEmpty ? nil : warnings.joined(separator: "\n")))
            persistQueue()
            await refreshResults()
            notifications.sendCompletion(for: job.url.lastPathComponent, id: job.id, needsAttention: !warnings.isEmpty)
        } catch {
            setStatus(job.id, Task.isCancelled || error is CancellationError ? .cancelled : .failed(error.localizedDescription))
        }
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
            let found = await slides.slides(for: job.url, in: slidesFolder)
            log.slides = found?.name
            let corrector = TranscriptCorrector(backend: backend, slides: found?.text ?? "", glossary: glossary)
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
        content.title = needsAttention ? "전사 완료 · 확인 필요" : "전사 완료"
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
