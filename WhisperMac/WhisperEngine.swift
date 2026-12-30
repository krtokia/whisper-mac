import AVFoundation
import Foundation
import WhisperCore
import whisper

enum SpeechModel: String, CaseIterable, Identifiable, Sendable {
    case turbo = "large-v3-turbo"
    case turboCompact = "large-v3-turbo-q5_0"
    case large = "large-v3"
    case largeCompact = "large-v3-q5_0"
    case medium
    case small

    var id: String { rawValue }

    var name: String {
        switch self {
        case .turbo: return "large-v3-turbo"
        case .turboCompact: return String(localized: "large-v3-turbo 압축")
        case .large: return "large-v3"
        case .largeCompact: return String(localized: "large-v3 압축")
        case .medium: return "medium"
        case .small: return "small"
        }
    }

    var size: String {
        switch self {
        case .turbo: return "1.6GB"
        case .turboCompact: return "574MB"
        case .large: return "3.1GB"
        case .largeCompact: return "1.1GB"
        case .medium: return "1.5GB"
        case .small: return "488MB"
        }
    }

    /// What the model is for, in a few words.
    var note: String {
        switch self {
        case .turbo: return String(localized: "빠르고 정확함")
        case .turboCompact: return String(localized: "메모리가 적은 맥에 맞음")
        case .large: return String(localized: "가장 큼, 몇 배 느림")
        case .largeCompact: return String(localized: "large-v3 를 줄인 것")
        case .medium: return String(localized: "한 단계 작은 모델")
        case .small: return String(localized: "가장 가볍고 덜 정확함")
        }
    }

    var fileName: String { "ggml-\(rawValue).bin" }

    var downloadURL: URL {
        URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")!
    }
}

/// The Silero model whisper.cpp uses to leave out stretches without speech, where Whisper invents text.
enum SpeechDetector {
    static let fileName = "ggml-silero-v6.2.0.bin"
    static let downloadURL = URL(string: "https://huggingface.co/ggml-org/whisper-vad/resolve/main/\(fileName)")!
}

enum ModelPreparation: Equatable, Sendable {
    case downloading(Double?)
    case loading
}

/// Where model files are kept and how they get there.
struct ModelStore: Sendable {
    let folder: URL

    func file(for model: SpeechModel) -> URL { folder.appendingPathComponent(model.fileName) }

    func has(_ model: SpeechModel) -> Bool { FileManager.default.fileExists(atPath: file(for: model).path) }

    func download(_ model: SpeechModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let detector = folder.appendingPathComponent(SpeechDetector.fileName)
        if !FileManager.default.fileExists(atPath: detector.path) {
            try await ModelDownload.fetch(SpeechDetector.downloadURL, to: detector, progress: { _ in })
        }
        // The file only gets its final name once it has arrived whole.
        try await ModelDownload.fetch(model.downloadURL, to: file(for: model), progress: progress)
    }
}

actor WhisperEngine: LectureDecoder {
    private static let sampleRate = 16_000.0
    /// Tokens of the prompt given to the glossary; whisper.cpp uses at most half its text context (224).
    private static let glossaryTokens = 160
    private static let contextCharacters = 120

    private let models: ModelStore
    private var loadedModel: SpeechModel?
    private var context: OpaquePointer?
    private var cachedWindow: LectureWindow?
    private var cachedSamples: [Float] = []

    init(models: ModelStore) {
        self.models = models
        whisper_log_set({ _, _, _ in }, nil)
    }

    deinit {
        if let context { whisper_free(context) }
    }

    func duration(of url: URL) throws -> Double {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioError(message: String(localized: "파일을 찾을 수 없습니다. 옮겼거나 지웠는지 확인해 주세요."))
        }
        guard let file = try? AVAudioFile(forReading: url) else {
            throw AudioError(message: String(localized: "소리를 읽을 수 없습니다. 파일이 깨졌거나 MP3 가 아닙니다."))
        }
        let duration = Double(file.length) / file.fileFormat.sampleRate
        guard duration.isFinite, duration > 0 else { throw WindowPlanner.PlanningError.invalidDuration }
        return duration
    }

    /// Loads a model that has already been downloaded.
    func prepare(model: SpeechModel) throws {
        if loadedModel == model, context != nil { return }

        if let context { whisper_free(context) }
        context = nil
        loadedModel = nil
        let file = models.file(for: model)
        var parameters = whisper_context_default_params()
        parameters.use_gpu = true
        parameters.flash_attn = true
        guard let loaded = whisper_init_from_file_with_params(file.path, parameters) else {
            // A model that will not load is of no use on the next run either.
            try? FileManager.default.removeItem(at: file)
            throw EngineError.missingModel
        }
        context = loaded
        loadedModel = model
    }

    func clearAudio() {
        cachedWindow = nil
        cachedSamples = []
    }

    func decode(
        audioURL: URL, window: LectureWindow, pass: DecodePass, glossary: Glossary, previousText: String
    ) async throws -> [TranscriptSegment] {
        guard let context else { throw EngineError.missingModel }
        try Task.checkCancellation()
        if cachedWindow != window {
            cachedSamples = try Self.samples(from: audioURL, start: window.start, end: window.end)
            guard !cachedSamples.isEmpty else { throw EngineError.emptyAudio }
            cachedWindow = window
        }

        let profile = pass.profile
        var parameters = whisper_full_default_params(
            profile.beamSize > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY
        )
        parameters.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        parameters.print_progress = false
        parameters.print_realtime = false
        parameters.print_timestamps = false
        parameters.print_special = false
        parameters.translate = false
        parameters.detect_language = false
        // Forget the text of the previous call: left in, the overlap looks already written and is skipped.
        parameters.no_context = true
        // Within this call each 30 seconds is still conditioned on the text before it, unless the pass turns it off.
        if !profile.carriesContext { parameters.n_max_text_ctx = 0 }
        parameters.temperature = profile.temperatures[0]
        parameters.temperature_inc = profile.temperatures.count > 1
            ? profile.temperatures[1] - profile.temperatures[0] : 0
        parameters.entropy_thold = Float(LectureConfiguration.compressionThreshold)
        parameters.logprob_thold = Float(LectureConfiguration.logProbabilityThreshold)
        parameters.no_speech_thold = Float(LectureConfiguration.silenceProbabilityThreshold)
        parameters.greedy.best_of = Int32(profile.bestOf)
        parameters.beam_search.beam_size = Int32(profile.beamSize)
        parameters.vad = true
        if let minimumSilence = profile.minimumSilence {
            parameters.vad_params.min_silence_duration_ms = Int32((minimumSilence * 1_000).rounded())
        }
        let detector = models.folder.appendingPathComponent(SpeechDetector.fileName).path

        // The glossary is repeated for every 30 seconds; without one, the previous window's ending opens this one.
        let glossaryPrompt = Self.glossaryPrompt(glossary, context: context)
        let prompt = glossaryPrompt.isEmpty ? String(previousText.suffix(Self.contextCharacters)) : glossaryPrompt
        parameters.carry_initial_prompt = !glossaryPrompt.isEmpty

        let cancelled = CancelFlag()
        parameters.abort_callback = { data in
            Unmanaged<CancelFlag>.fromOpaque(data!).takeUnretainedValue().isSet
        }
        parameters.abort_callback_user_data = Unmanaged.passUnretained(cancelled).toOpaque()

        let samples = cachedSamples
        let status = await withTaskCancellationHandler {
            LectureConfiguration.language.withCString { language in
                prompt.withCString { prompt in
                    detector.withCString { detector in
                        parameters.language = language
                        parameters.initial_prompt = prompt
                        parameters.vad_model_path = detector
                        return whisper_full(context, parameters, samples, Int32(samples.count))
                    }
                }
            }
        } onCancel: {
            cancelled.set()
        }
        try Task.checkCancellation()
        guard status == 0 else { throw EngineError.decodingFailed }

        let endOfText = whisper_token_eot(context)
        func time(_ centiseconds: Int64) -> Double {
            min(window.end, window.start + max(0, Double(centiseconds) / 100))
        }
        return (0..<whisper_full_n_segments(context)).map { index in
            let text = String(cString: whisper_full_get_segment_text(context, index))
            let logs = (0..<whisper_full_n_tokens(context, index))
                .filter { whisper_full_get_token_id(context, index, $0) < endOfText }
                .map { Double(log(max(whisper_full_get_token_p(context, index, $0), 1e-10))) }
            return TranscriptSegment(
                start: time(whisper_full_get_segment_t0(context, index)),
                end: time(whisper_full_get_segment_t1(context, index)),
                text: text,
                avgLogprob: logs.isEmpty ? nil : logs.reduce(0, +) / Double(logs.count),
                compressionRatio: Self.compressionRatio(text),
                noSpeechProb: Double(whisper_full_get_segment_no_speech_prob(context, index))
            )
        }
    }

    /// The glossary terms that fit the prompt budget, in file order.
    private static func glossaryPrompt(_ glossary: Glossary, context: OpaquePointer) -> String {
        var prompt = ""
        for term in glossary.terms {
            let longer = prompt.isEmpty ? term : prompt + ", " + term
            guard whisper_token_count(context, longer) <= glossaryTokens else { break }
            prompt = longer
        }
        return prompt
    }

    private static func compressionRatio(_ text: String) -> Double? {
        let data = Data(text.utf8)
        guard !data.isEmpty, let packed = try? (data as NSData).compressed(using: .zlib), packed.length > 0 else {
            return nil
        }
        return Double(data.count) / Double(packed.length)
    }

    /// The part of the file between `start` and `end` seconds as 16 kHz mono samples.
    private static func samples(from url: URL, start: Double, end: Double) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let source = file.processingFormat
        let first = AVAudioFramePosition((start * source.sampleRate).rounded())
        let last = min(file.length, AVAudioFramePosition((end * source.sampleRate).rounded()))
        guard first < last, let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(last - first)),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: source, to: target) else { return [] }
        file.framePosition = first
        try file.read(into: input, frameCount: AVAudioFrameCount(last - first))

        let capacity = AVAudioFrameCount(Double(input.frameLength) * sampleRate / source.sampleRate) + 4_096
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        var supplied = false
        var failure: NSError?
        let result = converter.convert(to: output, error: &failure) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        if let failure { throw failure }
        guard result != .error, let channel = output.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
    }
}

private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Downloads a model to a temporary name and moves it into place only when it is complete.
final class ModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let progress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?

    private init(destination: URL, progress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.progress = progress
    }

    static func fetch(_ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let download = ModelDownload(destination: destination, progress: progress)
        let session = URLSession(configuration: .default, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The temporary file is removed when this returns, so it has to be moved here.
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { throw EngineError.downloadFailed }
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? moveError {
            continuation?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}

private enum EngineError: LocalizedError {
    case missingModel
    case emptyAudio
    case decodingFailed
    case downloadFailed

    var errorDescription: String? {
        switch self {
        case .missingModel: return String(localized: "전사 모델을 불러올 수 없습니다.")
        case .emptyAudio: return String(localized: "이 구간에서 읽을 수 있는 오디오가 없습니다.")
        case .decodingFailed: return String(localized: "이 구간을 전사하지 못했습니다.")
        case .downloadFailed: return String(localized: "전사 모델을 내려받지 못했습니다.")
        }
    }
}

/// A recording that cannot be opened, said in words the queue can show.
struct AudioError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
