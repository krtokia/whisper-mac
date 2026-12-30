# WhisperKit API 확인

GitHub에서 `argmaxinc/WhisperKit`의 최신 정식 릴리스를 조회해 이름이 바뀐 `argmaxinc/argmax-oss-swift`의 **v1.1.1** 태그 소스를 확인했습니다. `project.yml`은 이 버전의 `WhisperKit` 제품을 고정합니다. [GitHub 릴리스](https://github.com/argmaxinc/argmax-oss-swift/releases/tag/v1.1.1)

## 품질 근거

| 항목 | v1.1.1 소스와 앱의 처리 |
| --- | --- |
| 평균 로그 확률 | `TranscriptionSegment.avgLogprob: Float`가 있습니다. 디코딩 결과의 값을 세그먼트에 전달합니다. |
| 압축비 | `TranscriptionSegment.compressionRatio: Float`가 있습니다. 디코딩 결과의 값을 세그먼트에 전달합니다. |
| 무음 확률 | `TranscriptionSegment.noSpeechProb: Float`가 있지만 `TextDecoder`가 상수 0을 반환합니다. 앱은 품질 분석에서 미수집 값으로 취급하며, 내장 무음 점수 필터를 끕니다. Core는 값을 제공하는 디코더의 무음 점수를 계산할 수 있습니다. SDK가 계산을 지원하면 매핑할 TODO를 두었습니다. |
| 단어 타이밍 | `DecodingOptions.wordTimestamps`와 `TranscriptionSegment.words: [WordTiming]?`가 있지만 앱은 끕니다. `promptTokens`를 함께 주면 앞쪽 낱말이 길이 0으로 몰리고 세그먼트 끝 시각도 실제보다 앞당겨집니다(M4 Pro, v1.1.1에서 프롬프트 없이는 정상). 용어집 프롬프트가 항상 들어가므로 쓸 수 없습니다. 세그먼트 시각은 VAD 청크 시각이고, 창 경계에서 겹친 말은 WhisperCore가 앞 창의 끝 글과 비교해 잘라냅니다. |
| 경계·점수 | 두 번째 창부터 창 시작 20초 미만의 세그먼트에 경계 플래그를 붙입니다. 점수 계산식은 유지하고 반복 플래그만 있을 때 재전사를 건너뜁니다. 기본에 본문이 있으면 빈 후보로 교체하지 않습니다. 최종 결과는 앞 창에서 남긴 글이 끝난 시각부터 이어 붙이고, 그 시각에 걸친 세그먼트는 앞 창의 끝 글과 겹치는 첫머리만 뺍니다. |

[세그먼트 선언](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/Models.swift#L574), [품질 필드 매핑](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/Text/SegmentSeeker.swift#L122), [무음 확률의 상수 값](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/TextDecoder.swift#L821)

## 디코딩과 우회

| 항목 | v1.1.1 소스와 앱의 처리 |
| --- | --- |
| 구간 전사 | `DecodingOptions.clipTimestamps: [Float]`는 초 단위 구간을 받습니다. 앱은 `AudioProcessor.loadAudioAsFloatArray(fromPath:startTime:endTime:)`로 8분씩 읽고 재전사에 같은 샘플을 재사용합니다. `transcribe(audioArray:decodeOptions:)`의 시간에 창 시작과 VAD 청크 오프셋을 더합니다. |
| 언어와 초기 프롬프트 | `language: "ko"`, `detectLanguage: false`, `promptTokens: [Int]?`를 사용합니다. 공개 토크나이저의 `encode(text:)`로 용어집을 앞에서부터 최대 111토큰까지 넣습니다. |
| 앞 문맥 | `condition_on_previous_text`에 해당하는 옵션은 없습니다. 이전 창의 소유 구간 중 새 창보다 앞선 텍스트와 직전 VAD 청크의 텍스트를 최대 48토큰으로 이어 붙입니다. 용어집을 우선하고, 문맥을 끄는 후보에도 용어집을 전달합니다. SDK 내부 디코딩 단계별 문맥 승계는 지원 시 연결할 TODO로 남깁니다. |
| 온도 | `temperature`, `temperatureIncrementOnFallback`, `temperatureFallbackCount`로 기본 0 → 0.2 → 0.4, 재전사 (b) 0 → 0.15를 표현합니다. 단계는 압축비·로그 확률 등 SDK의 실패 판정에 따라 올라갑니다. |
| Beam / best-of | 해당 옵션이 없습니다. `topK: 8` 또는 `10`으로 양의 온도에서 토큰 샘플링 범위를 조절합니다. 온도 0에서는 greedy가 사용됩니다. 실제 beam과 best-of 연동은 TODO입니다. |
| VAD·700ms 무음 | `EnergyVAD`와 `VADAudioChunker`를 사용합니다. VAD는 조용한 지점에서 청크 경계를 잡으며, 정확히 0인 청크는 건너뜁니다. (a)는 VAD가 찾은 무음 중 700ms 미만을 발화로 표시해 그 지점에서 분할할 가능성을 없앱니다. Faster Whisper의 무음 구간 삭제 설정에 해당하는 필드는 없습니다. SDK 청크 일괄 전사가 청크 오류를 로그로만 남길 수 있어 앱은 청크별로 전사하고 오류를 받습니다. |
| 4·5단어 반복 금지 | 단어 n-gram 금지 옵션이 없습니다. SDK의 압축비 기반 온도 fallback과 WhisperCore의 반복 밀도·후보 점수를 사용합니다. 단어 반복 제한 연동은 TODO입니다. |
| 모델과 다운로드 | `WhisperKit.download(variant:downloadBase:progressCallback:)`가 반환한 URL을 `WhisperKitConfig(modelFolder:tokenizerFolder:verbose:prewarm:load:download:)`에 전달합니다. Hugging Face의 `openai_whisper-large-v3-v20240930`(OpenAI large-v3-turbo)과 `openai_whisper-large-v3` 이름으로 다운로드합니다. 이름이 비슷한 `openai_whisper-large-v3_turbo`는 large-v3 전체 디코더를 쓰는 다른 모델입니다. 다른 모델로 추가 재전사는 설정 자리만 제공합니다. |

[DecodingOptions](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/Configurations.swift#L162), [프롬프트 토큰 한도](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/TextDecoder.swift#L198), [온도와 샘플링](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/Text/TokenSampler.swift), [구간 로딩](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/Audio/AudioProcessor.swift#L342), [VAD 청크 처리](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/Audio/AudioChunker.swift), [모델 다운로드·전사 공개 API](https://github.com/argmaxinc/argmax-oss-swift/blob/v1.1.1/Sources/WhisperKit/Core/WhisperKit.swift), [모델 저장소](https://huggingface.co/argmaxinc/whisperkit-coreml/tree/main)

리눅스에서는 태그 소스와 API 연결을 검토했습니다. Xcode 빌드, 실제 모델 다운로드·로딩, 한국어 전사의 처리량·메모리와 VAD 분할 결과는 M4 Pro에서 확인이 필요합니다.
