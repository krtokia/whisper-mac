import AVFoundation
import Foundation
import WhisperCore
import WhisperKit

enum SpeechModel: String, CaseIterable, Identifiable, Sendable {
    case turbo = "large-v3-turbo"
    case large = "large-v3"

    var id: String { rawValue }

    var variant: String {
        switch self {
        case .turbo: return "openai_whisper-large-v3-v20240930"
        case .large: return "openai_whisper-large-v3"
        }
    }
}

enum ModelPreparation: Equatable, Sendable {
    case downloading(Double?)
    case loading
}

actor WhisperEngine: LectureDecoder {
    private let modelCache: URL
    private var loadedModel: SpeechModel?
    private var kit: WhisperKit?
    private var cachedWindow: LectureWindow?
    private var cachedSamples: [Float] = []

    init(modelCache: URL) {
        self.modelCache = modelCache
    }

    func duration(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let duration = Double(file.length) / file.fileFormat.sampleRate
        guard duration.isFinite, duration > 0 else { throw WindowPlanner.PlanningError.invalidDuration }
        return duration
    }

    func prepare(
        model: SpeechModel,
        stage: @Sendable (ModelPreparation) async -> Void,
        downloadProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        if loadedModel == model, kit != nil { return }

        kit = nil
        loadedModel = nil
        try FileManager.default.createDirectory(at: modelCache, withIntermediateDirectories: true)

        // The marker stores the path returned by the SDK only after a successful load.
        let marker = modelCache.appendingPathComponent(model.variant + ".path")
        let readyPath = try? String(contentsOf: marker, encoding: .utf8)
        var folder = readyPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let cached = folder, !FileManager.default.fileExists(atPath: cached.path) {
            folder = nil
        }
        if folder == nil {
            await stage(.downloading(nil))
            folder = try await WhisperKit.download(variant: model.variant, downloadBase: modelCache) { progress in
                if progress.totalUnitCount > 0 {
                    downloadProgress(min(1, max(0, progress.fractionCompleted)))
                }
            }
        }
        guard let folder else { throw EngineError.missingModel }
        try Task.checkCancellation()

        await stage(.loading)
        do {
            let config = WhisperKitConfig(
                modelFolder: folder.path,
                tokenizerFolder: modelCache,
                verbose: false,
                prewarm: true,
                load: true,
                download: false
            )
            let ready = try await WhisperKit(config)
            try Task.checkCancellation()
            try folder.path.write(to: marker, atomically: true, encoding: .utf8)
            kit = ready
            loadedModel = model
        } catch {
            if !Task.isCancelled { try? FileManager.default.removeItem(at: marker) }
            throw error
        }
    }

    func clearAudio() {
        cachedWindow = nil
        cachedSamples = []
    }

    func decode(
        audioURL: URL, window: LectureWindow, pass: DecodePass, glossary: Glossary, previousText: String
    ) async throws -> [TranscriptSegment] {
        guard let kit, let tokenizer = kit.tokenizer, let modelWindow = kit.featureExtractor.windowSamples else {
            throw EngineError.missingModel
        }
        try Task.checkCancellation()
        if cachedWindow != window {
            cachedSamples = try AudioProcessor.loadAudioAsFloatArray(
                fromPath: audioURL.path, startTime: window.start, endTime: window.end
            )
            guard !cachedSamples.isEmpty else { throw EngineError.emptyAudio }
            cachedWindow = window
        }

        let profile = pass.profile
        let vad: VoiceActivityDetector
        if let minimumSilence = profile.minimumSilence {
            // TODO: Prefer the SDK's minimum-silence option if it becomes available.
            vad = MinimumSilenceVAD(minimumSilence: minimumSilence)
        } else {
            vad = EnergyVAD()
        }
        // Transcribe each SDK VAD chunk directly so a failing chunk throws and the next chunk can use its text.
        let chunks = try await VADAudioChunker(windowPadding: 0, vad: vad)
            .chunkAll(audioArray: cachedSamples, maxChunkLength: modelWindow, decodeOptions: nil)

        let promptLimit = Constants.maxTokenContext / 2 - 1
        let contextLimit = 48
        func encode(_ text: String) -> [Int] {
            tokenizer.encode(text: text).filter { $0 < tokenizer.specialTokens.specialTokenBegin }
        }
        let glossaryTokens = glossary.promptTokens(limit: promptLimit, encode: encode)
        var context = previousText
        var segments: [TranscriptSegment] = []

        for chunk in chunks {
            try Task.checkCancellation()
            guard chunk.audioSamples.contains(where: { $0 != 0 }) else { continue }
            let budget = min(contextLimit, promptLimit - glossaryTokens.count)
            // TODO: Use native previous-text conditioning if the SDK exposes it.
            let contextTokens = profile.carriesContext && budget > 0 && !context.isEmpty
                ? Array(encode(" " + context).suffix(budget)) : []
            let prompt = glossaryTokens + contextTokens
            // TODO: Use real beam/best-of and word n-gram blocking if the SDK adds them.
            // topK and compression-triggered fallback approximate those settings.
            let options = DecodingOptions(
                language: LectureConfiguration.language,
                temperature: profile.temperatures[0],
                temperatureIncrementOnFallback: profile.temperatures[1] - profile.temperatures[0],
                temperatureFallbackCount: profile.temperatures.count - 1,
                topK: profile.bestOf,
                detectLanguage: false,
                skipSpecialTokens: true,
                wordTimestamps: false,
                windowClipTime: 0,
                promptTokens: prompt.isEmpty ? nil : prompt,
                compressionRatioThreshold: Float(LectureConfiguration.compressionThreshold),
                logProbThreshold: Float(LectureConfiguration.logProbabilityThreshold),
                noSpeechThreshold: nil,
                concurrentWorkerCount: 1
            )
            let results = try await kit.transcribe(audioArray: chunk.audioSamples, decodeOptions: options)
            let offset = window.start + Double(chunk.seekOffsetIndex) / Double(WhisperKit.sampleRate)
            let chunkEnd = min(window.end, offset + Double(chunk.audioSamples.count) / Double(WhisperKit.sampleRate))
            func timestamp(_ seconds: Float) -> Double {
                guard seconds.isFinite else { return offset }
                let localSeconds = (Double(seconds) * 10_000).rounded() / 10_000
                return min(chunkEnd, offset + max(0, localSeconds))
            }
            let decoded = results.flatMap(\.segments).map { segment in
                TranscriptSegment(
                    start: timestamp(segment.start), end: timestamp(segment.end), text: segment.text,
                    avgLogprob: Double(segment.avgLogprob), compressionRatio: Double(segment.compressionRatio),
                    // TODO: Pass segment.noSpeechProb once WhisperKit computes it.
                    noSpeechProb: nil,
                    words: (segment.words ?? []).map {
                        TranscriptWord(text: $0.word, start: timestamp($0.start), end: timestamp($0.end))
                    }
                )
            }
            segments.append(contentsOf: decoded)

            if profile.carriesContext {
                let newText = decoded.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !newText.isEmpty {
                    context = String((context + " " + newText).suffix(LectureConfiguration.contextCharacters))
                }
            }
        }
        return segments
    }
}

private final class MinimumSilenceVAD: VoiceActivityDetector, @unchecked Sendable {
    private let detector: EnergyVAD
    private let minimumSamples: Int

    init(minimumSilence: Double) {
        let detector = EnergyVAD()
        self.detector = detector
        minimumSamples = Int((minimumSilence * Double(detector.sampleRate)).rounded())
        super.init(sampleRate: detector.sampleRate, frameLengthSamples: detector.frameLengthSamples)
    }

    override func voiceActivity(in waveform: [Float]) -> [Bool] {
        var activity = detector.voiceActivity(in: waveform)
        var start = 0
        while start < activity.count {
            if activity[start] {
                start += 1
                continue
            }
            var end = start + 1
            while end < activity.count, !activity[end] { end += 1 }
            let samples = min(waveform.count, end * frameLengthSamples) - start * frameLengthSamples
            if samples < minimumSamples {
                activity.replaceSubrange(start..<end, with: repeatElement(true, count: end - start))
            }
            start = end
        }
        return activity
    }
}

private enum EngineError: LocalizedError {
    case missingModel
    case emptyAudio

    var errorDescription: String? {
        switch self {
        case .missingModel: return "전사 모델이나 토크나이저를 불러올 수 없습니다."
        case .emptyAudio: return "이 구간에서 읽을 수 있는 오디오가 없습니다."
        }
    }
}
