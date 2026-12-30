# WhisperMac

긴 한국어 강의 MP3를 Mac에서 전사하고, NotebookLM과 강의 검색에 넣을 수 있는 UTF-8 TXT로 저장합니다. 파일 여러 개를 대기열에 넣으면 한 번에 하나씩 처리하고 완료 시 macOS 알림을 보냅니다.

## Mac에서 빌드

Apple Silicon Mac, macOS 14 이상, Xcode 16 이상이 필요합니다. 저장소 루트에서 다음을 실행합니다.

```sh
brew install xcodegen
scripts/fetch-whisper.sh && xcodegen
open WhisperMac.xcodeproj
```

`scripts/fetch-whisper.sh`는 미리 빌드된 whisper.cpp 프레임워크를 `Packages/WhisperCpp/`에 받습니다(저장소에는 넣지 않습니다). **WhisperMac** 스킴과 **My Mac**을 골라 Run(⌘R)을 누릅니다. 로컬 실행용 서명으로 설정했습니다. 첫 MP3를 넣으면 Hugging Face에서 모델 파일(`ggml-large-v3-turbo.bin`, 약 1.6GB)을 받고, 진행률은 대기열에 표시됩니다.

WhisperCore는 macOS와 리눅스에서 Swift 5.10 이상으로 테스트할 수 있습니다.

```sh
swift test
```

## 사용 및 설정

- **대기열** 탭에 Finder에서 MP3를 놓거나 **파일 추가…**를 누릅니다. 전사 중에 추가한 파일은 뒤에 붙습니다. 앱을 다시 실행하면 대기 중이던 파일과 중단된 파일이 복원됩니다. 중단된 파일은 첫 창부터 다시 전사합니다.
- **결과** 탭에서 `13주차`처럼 파일 이름 일부를 입력합니다. **검색된 것 전부** 또는 ⌘/⇧ 클릭으로 필요한 결과를 고르고, **ZIP 내보내기…**에서 저장 위치를 선택합니다. 삭제는 확인을 거치며 해당 결과의 원본과 보고서도 함께 지웁니다.
- **설정**에서 기본 모델(`large-v3-turbo` 또는 `large-v3`)과 복사할 폴더를 고릅니다. 새 파일을 시작할 때 설정을 읽습니다. 내부 저장이 끝난 뒤 지정한 폴더에 TXT를 복사하며, 복사가 실패하면 대기열에서 사유를 볼 수 있습니다.
- **과목별 용어집**에서 과목을 선택하거나 이름을 입력하고 **열기**를 누릅니다. 한 줄에 한 낱말을 적고 **용어집 저장**을 누릅니다. `마케팅관리론_03주차_1강.mp3`은 `마케팅관리론.txt`를 읽습니다. 두 자리 주차와 강 번호가 있는 파일 이름에서 과목을 추출합니다.
- 결과의 TXT 이름은 입력의 확장자만 바꿉니다. 같은 이름의 MP3를 처리하면 기존 결과, 원본, 보고서를 덮어씁니다. 분 표시는 한 시간 뒤에도 `[60:00]`, `[61:00]`으로 계속됩니다.

## 구조

| 저장소 | 내용 |
| --- | --- |
| `Sources/WhisperCore/` | 창 계획, 품질 점수와 후보 선택, 경계 병합, 이름과 용어집, TXT 형식, 후처리 인터페이스 |
| `Tests/WhisperCoreTests/` | 플랫폼 독립 XCTest |
| `WhisperMac/` | SwiftUI 대기열·결과·설정, whisper.cpp 연결, 저장과 ZIP |
| `project.yml` | XcodeGen 설정 |
| `Packages/WhisperCpp/`, `scripts/` | whisper.cpp 프레임워크(b5907) 패키지와 내려받기 스크립트 |
| `docs/` | 전사 엔진 메모(whisper.cpp, 이전 WhisperKit 확인 기록)와 agy 후처리 메모 |

런타임 파일은 `~/Library/Application Support/WhisperMac/` 아래에 저장합니다.

| 폴더 | 내용 |
| --- | --- |
| `results/` | 최종 TXT |
| `raw/` | 창별 기본 전사 TXT. 겹친 원본 구간도 보존합니다. |
| `reports/` | 창마다 후보 세그먼트, 품질 근거·점수, 선택 결과를 기록한 JSON |
| `glossary/` | 과목별 용어집 TXT |
| `models/` | 다운로드한 모델·토크나이저 |

## 첫 판에서 확인할 부분

리눅스에서 WhisperCore를 검증했습니다. Mac에서는 처음 패키지 해석과 로컬 서명, 모델 다운로드·Core ML 로드, 긴 MP3의 창 경계와 한국어 용어 반영, Finder 드롭과 ZIP 내보내기, 알림 권한을 확인해야 합니다. WhisperKit 옵션 대응과 무음 확률의 한계는 [WhisperKit API 메모](docs/whisperkit-api.md)에 정리했습니다.

다른 모델로 추가 재전사하는 옵션과 agy 후처리는 설정에 자리만 뒀습니다. 후처리 연동 시 주의할 점은 [agy 메모](docs/agy-notes.md)에 담았습니다.
