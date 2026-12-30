import Foundation

public enum LectureConfiguration {
    public static let language = "ko"
    public static let windowSeconds = 480.0
    public static let overlapSeconds = 18.0
    public static let boundarySeconds = 20.0
    public static let duplicateSimilarity = 0.92
    /// Share of a straddling segment's opening that must also be in the kept transcript's end to count as a repeat.
    public static let overlapSimilarity = 0.7
    public static let repetitionGramSize = 3
    public static let repetitionThreshold = 0.35
    public static let logProbabilityThreshold = -1.0
    public static let compressionThreshold = 2.4
    public static let silenceProbabilityThreshold = 0.6
    public static let minimumWordSeconds = 0.04
    public static let maximumWordSeconds = 2.0
    public static let retryRisk = 0.35
    public static let minimumImprovement = 3.0
    public static let minimumRetainedCoverage = 0.6
    public static let flagWeight = 0.10
    public static let repetitionWeight = 0.35
    public static let baseScore = 100.0
    public static let riskPenalty = 35.0
    public static let lowConfidencePenalty = 4.0
    public static let compressionPenalty = 3.0
    public static let silencePenalty = 2.0
    public static let contextCharacters = 1_000
    public static let postProcessingCharacterTolerance = 0.15
    /// Transcript characters sent to the correction assistant in one request.
    public static let correctionPieceCharacters = 1_500
    public static let correctionRequestsAtOnce = 4
    public static let correctionMinimumCharacters = 2
    public static let correctionMaximumCharacters = 15
    /// Characters between the shared start and end of a replacement that may differ.
    public static let correctionChangedCharacters = 5
    /// Slide text sent with every correction request, at most.
    public static let slideCharacters = 12_000
    /// Share of a slide file's own words that must appear in the transcript to pair them by content.
    public static let slideMatchShare = 0.35
    /// How far ahead of the runner-up the best slide file must be.
    public static let slideMatchLead = 1.4
    public static let slideMatchMinimumWords = 10
}

public enum DecodePass: String, Codable, Sendable {
    case baseline
    case withoutContext = "without_context"
    case widerSampling = "wider_sampling"

    public var profile: DecodeProfile {
        switch self {
        case .baseline:
            return DecodeProfile(beamSize: 8, bestOf: 8, temperatures: [0, 0.2, 0.4],
                                 carriesContext: true, minimumSilence: nil, noRepeatWords: 4)
        case .withoutContext:
            return DecodeProfile(beamSize: 8, bestOf: 8, temperatures: [0, 0.2, 0.4],
                                 carriesContext: false, minimumSilence: 0.7, noRepeatWords: 5)
        case .widerSampling:
            return DecodeProfile(beamSize: 10, bestOf: 10, temperatures: [0, 0.15],
                                 carriesContext: true, minimumSilence: nil, noRepeatWords: 4)
        }
    }
}

public struct DecodeProfile: Sendable {
    public let beamSize: Int
    public let bestOf: Int
    public let temperatures: [Float]
    public let carriesContext: Bool
    public let minimumSilence: Double?
    public let noRepeatWords: Int
}
