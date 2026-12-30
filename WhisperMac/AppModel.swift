import Foundation
import SwiftUI
import UserNotifications
import WhisperCore

enum JobStatus: Equatable {
    case waiting
    case model(ModelPreparation)
    case transcribing(Int, Int)
    case verifying(Int, Int)
    case saving
    case completed(copyError: String?)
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
        case .saving: return "저장 중"
        case .completed(nil): return "완료"
        case .completed(.some): return "완료 · 폴더 복사 실패"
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
        case .waiting, .model, .transcribing, .verifying: return true
        default: return false
        }
    }

    var shouldRestore: Bool {
        switch self {
        case .waiting, .model, .transcribing, .verifying, .saving: return true
        default: return false
        }
    }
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
    @Published var model: SpeechModel {
        didSet { defaults.set(model.rawValue, forKey: Self.modelKey) }
    }
    @Published var copyFolder: URL? {
        didSet { defaults.set(copyFolder, forKey: Self.copyKey) }
    }

    private static let queueKey = "pendingLectureURLs"
    private static let modelKey = "speechModel"
    private static let copyKey = "copyFolderURL"
    private static let supportRoot = URL.applicationSupportDirectory.appendingPathComponent("WhisperMac", isDirectory: true)
    private let defaults = UserDefaults.standard
    private let library = LectureLibrary(root: AppModel.supportRoot)
    private let engine = WhisperEngine(modelCache: AppModel.supportRoot.appendingPathComponent("models", isDirectory: true))
    private let notifications = CompletionNotifications()
    private var activeJob: UUID?
    private var activeTask: Task<Void, Never>?
    private var activated = false

    init() {
        model = defaults.string(forKey: Self.modelKey).flatMap(SpeechModel.init(rawValue:)) ?? .turbo
        copyFolder = defaults.url(forKey: Self.copyKey)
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
        defer { ProcessInfo.processInfo.endActivity(activity) }

        do {
            try Task.checkCancellation()
            let duration = try await engine.duration(of: job.url)
            let glossary = try await library.glossary(for: LectureFilename.course(in: job.url))
            try await engine.prepare(model: model, stage: { [weak self] preparation in
                await self?.updateRunning(job.id, status: .model(preparation))
            }, downloadProgress: { [weak self] fraction in
                Task { @MainActor in
                    guard let self,
                          self.jobs.first(where: { $0.id == job.id })?.status.isDownloading == true else { return }
                    self.updateRunning(job.id, status: .model(.downloading(fraction)))
                }
            })
            let output = try await LecturePipeline(decoder: engine).run(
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
            updateRunning(job.id, status: .saving)
            let copyError = try await library.save(output, for: job.url, copyFolder: copyFolder)
            setStatus(job.id, .completed(copyError: copyError))
            persistQueue()
            await refreshResults()
            notifications.sendCompletion(for: job.url.lastPathComponent, id: job.id, copyFailed: copyError != nil)
        } catch {
            setStatus(job.id, Task.isCancelled || error is CancellationError ? .cancelled : .failed(error.localizedDescription))
        }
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

    func sendCompletion(for name: String, id: UUID, copyFailed: Bool) {
        let content = UNMutableNotificationContent()
        content.title = copyFailed ? "전사 완료 · 폴더 복사 실패" : "전사 완료"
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
