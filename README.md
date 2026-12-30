# WhisperMac

긴 한국어 강의 MP3를 Mac에서 전사하고, NotebookLM과 강의 검색에 넣을 수 있는 UTF-8 TXT로 저장합니다. 파일 여러 개를 대기열에 넣으면 한 번에 하나씩 처리하고 완료 시 macOS 알림을 보냅니다.

## Mac에서 빌드

Apple Silicon Mac, macOS 14 이상, Xcode 16 이상이 필요합니다. 저장소 루트에서 다음을 실행합니다.

```sh
brew install xcodegen
scripts/fetch-whisper.sh && xcodegen
open WhisperMac.xcodeproj
```

`scripts/fetch-whisper.sh`는 미리 빌드된 whisper.cpp 프레임워크를 `Packages/WhisperCpp/`에 받습니다(저장소에는 넣지 않습니다). **WhisperMac** 스킴과 **My Mac**을 골라 Run(⌘R)을 누릅니다. 로컬 실행용 서명으로 설정했습니다. 모델이 하나도 없는 채로 처음 열면 Hugging Face에서 `large-v3-turbo`(약 1.6GB)를 받기 시작합니다.

명령줄에서 빌드해 바로 열 수도 있습니다.

```sh
xcodebuild -project WhisperMac.xcodeproj -scheme WhisperMac -configuration Release -derivedDataPath .build/xcode build
open .build/xcode/Build/Products/Release/WhisperMac.app
```

WhisperCore는 macOS와 리눅스에서 Swift 5.10 이상으로 테스트할 수 있습니다.

```sh
swift test
```

## 사용

- **대기열**에 MP3를 끌어다 놓거나 `⌘O`로 고릅니다. 한 번에 하나씩 받아 적고, 끝나면 macOS 알림이 옵니다.
- **결과**에서 TXT를 열거나, 여러 개를 골라 ZIP으로 내보냅니다. 줄 앞의 점 색으로 교정 상태를 봅니다.
- **교안**에 강의 교안 PDF를 넣어 두면 낱말 교정이 그 글을 참고합니다. 강의와 교안은 이름이나 내용으로 자동으로 짝짓습니다.
- **설정**(`⌘,`)에서 전사 모델, 낱말 교정 방식(Claude API, ChatGPT API, Claude Code, Codex), 과목별 용어집, 저장 공간을 다룹니다.

화면마다의 동작은 [기능 명세](docs/features.md)에 하나씩 적혀 있습니다.

## 구조

| 저장소 | 내용 |
| --- | --- |
| `Sources/WhisperCore/` | 창 계획, 품질 점수와 후보 선택, 경계 병합, 이름과 용어집, TXT 형식, 낱말 교정과 교안 짝짓기 |
| `Tests/WhisperCoreTests/` | 플랫폼 독립 XCTest |
| `WhisperMac/` | SwiftUI 대기열·결과·교안·설정 창, whisper.cpp 연결, 교정 서비스 연결, 저장과 ZIP |
| `project.yml` | XcodeGen 설정 |
| `Packages/WhisperCpp/`, `scripts/` | whisper.cpp 프레임워크(b5907) 패키지와 내려받기 스크립트 |
| `docs/` | 기능 명세, 전사 엔진 메모(whisper.cpp, 이전 WhisperKit 확인 기록), 예전 agy 후처리 메모 |

런타임 파일은 `~/Library/Application Support/WhisperMac/` 아래에 저장합니다.

| 폴더 | 내용 |
| --- | --- |
| `results/` | 최종 TXT |
| `raw/` | 창별 기본 전사 TXT. 겹친 원본 구간도 보존합니다. |
| `reports/` | 창마다 후보 세그먼트, 품질 근거·점수, 선택 결과를 기록한 JSON |
| `glossary/` | 과목별 용어집 TXT |
| `slides/` | 넣어 둔 교안 PDF 와 읽어 둔 글자 |
| `models/` | 받은 전사 모델 |
| `keys.json` | API 키 |

## 라이선스

[MIT](LICENSE). 전사 엔진 whisper.cpp 도 MIT 입니다.
