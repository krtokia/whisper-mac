import AppKit
import SwiftUI

struct CorrectionView: View {
    @ObservedObject var app: AppModel
    @State private var key = ""
    @State private var keySaved = false

    private var method: CorrectionMethod { app.correctionMethod }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Picker("교정 방식", selection: $app.correctionMethod) {
                    ForEach(CorrectionMethod.allCases) { method in
                        Text(method.label).tag(method)
                    }
                }

                if method.usesKey {
                    LabeledContent("API 키") {
                        HStack {
                            SecureField("", text: $key)
                                .onSubmit(saveKey)
                                .accessibilityLabel("API 키")
                            Button(keySaved ? "저장됨" : "저장", action: saveKey)
                                .disabled(keySaved)
                        }
                    }
                }

                if method != .off {
                    TextField("모델", text: Binding(
                        get: { app.correctionModel(for: method) },
                        set: { app.setCorrectionModel($0, for: method) }
                    ), prompt: Text(method.defaultModel.isEmpty ? "도구의 기본 모델" : method.defaultModel))
                }

                if let command = method.command {
                    LabeledContent("설치된 명령") {
                        Text(InstalledCommand.find(command)?.path ?? "\(command) 명령을 찾을 수 없습니다")
                            .foregroundStyle(InstalledCommand.find(command) == nil ? .red : .secondary)
                    }
                }

                LabeledContent("교안 폴더") {
                    HStack {
                        Text(app.slidesFolder?.path ?? "지정 안 함")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(app.slidesFolder?.path ?? "")
                        Button("선택…", action: chooseSlidesFolder)
                        Button("해제") { app.slidesFolder = nil }
                            .disabled(app.slidesFolder == nil)
                    }
                }
            }

            Text("""
            전사가 끝나면 잘못 알아들은 낱말만 골라 고칩니다(예: 유효설비 → 유휴설비). 문장은 다시 쓰지 않습니다. \
            고친 내용은 강의마다 보고서에 남고, 고치기 전 글은 따로 보관됩니다.

            교안 PDF 는 녹음 파일 옆이나 교안 폴더에서 찾습니다. 이름이 녹음과 같거나, 과목 이름이 들어 있고 \
            "주차-강" 숫자로 끝나면 됩니다(예: 마케팅관리론1-2.pdf). 교안이 없어도 문맥만으로 고칩니다.

            켜 두면 녹취록과 교안 글이 선택한 서비스로 전송됩니다.
            """)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Spacer()
        }
        .padding(8)
        .onAppear(perform: loadKey)
        .onChange(of: app.correctionMethod) { _, _ in loadKey() }
        .onChange(of: key) { _, _ in keySaved = false }
    }

    private func loadKey() {
        key = app.correctionKey(for: method)
        keySaved = !key.isEmpty
    }

    private func saveKey() {
        app.setCorrectionKey(key, for: method)
        keySaved = app.message == nil
    }

    private func chooseSlidesFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = app.slidesFolder
        panel.begin { response in
            if response == .OK { app.slidesFolder = panel.url }
        }
    }
}
