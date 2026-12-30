import AppKit
import SwiftUI

/// The settings window (⌘,): things chosen once and then left alone.
struct SettingsView: View {
    @ObservedObject var app: AppModel
    @AppStorage("settingsTab") private var tab = "models"

    var body: some View {
        TabView(selection: $tab) {
            ModelsPane(app: app)
                .tabItem { Label(String(localized: "전사 모델"), systemImage: "waveform") }
                .tag("models")
            CorrectionPane(app: app)
                .tabItem { Label(String(localized: "낱말 교정"), systemImage: "text.badge.checkmark") }
                .tag("correction")
            GlossaryPane(app: app)
                .tabItem { Label(String(localized: "용어집"), systemImage: "character.book.closed") }
                .tag("glossary")
            StoragePane(app: app)
                .tabItem { Label(String(localized: "저장 공간"), systemImage: "internaldrive") }
                .tag("storage")
        }
        .frame(width: 600)
    }
}

private struct ModelsPane: View {
    @ObservedObject var app: AppModel
    @State private var modelToDelete: SpeechModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                VStack(spacing: 0) {
                    ForEach(SpeechModel.allCases) { model in
                        if model != SpeechModel.allCases.first { Divider() }
                        ModelRow(app: app, model: model) { modelToDelete = model }
                    }
                }
            }

            Text(String(localized: "고른 모델이 아직 없으면 전사를 시작할 때 받습니다. 쓰지 않는 모델은 지워 공간을 비울 수 있습니다."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .confirmationDialog(
            String(localized: "\(modelToDelete?.name ?? String()) 모델을 지울까요?"),
            isPresented: Binding(get: { modelToDelete != nil }, set: { if !$0 { modelToDelete = nil } }),
            presenting: modelToDelete
        ) { model in
            Button(String(localized: "지우기"), role: .destructive) { app.deleteModel(model) }
        } message: { model in
            Text(String(localized: "\(model.size)가 비워집니다. 다시 쓰려면 새로 받아야 합니다."))
        }
    }
}

private struct CorrectionPane: View {
    @ObservedObject var app: AppModel
    @State private var key = ""
    @State private var savedKey = ""

    private var method: CorrectionMethod { app.correctionMethod }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(spacing: 0) {
                    ForEach(CorrectionMethod.allCases) { choice in
                        if choice != .off { Divider() }
                        MethodRow(app: app, method: choice)
                    }
                }
            } label: {
                Text(String(localized: "낱말 교정")).font(.headline)
            }

            if method != .off {
                GroupBox {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                        if method.usesKey {
                            GridRow {
                                Text(String(localized: "API 키"))
                                HStack {
                                    SecureField(String(localized: "키를 붙여 넣으세요"), text: $key)
                                        .textFieldStyle(.roundedBorder)
                                        .onSubmit(saveKey)
                                        .accessibilityLabel(String(localized: "API 키"))
                                    Button(key == savedKey && !key.isEmpty ? String(localized: "저장됨") : String(localized: "저장"), action: saveKey)
                                        .disabled(key == savedKey)
                                }
                            }
                        }
                        GridRow {
                            Text(String(localized: "모델"))
                            HStack {
                            TextField("", text: Binding(
                                get: { app.correctionModel(for: method) },
                                set: { app.setCorrectionModel($0, for: method) }
                            ), prompt: Text(method.defaultModel.isEmpty ? String(localized: "도구의 기본 모델") : String(localized: "\(method.defaultModel) (기본)")))
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel(String(localized: "모델"))
                            if !method.suggestedModels.isEmpty {
                                Menu(String(localized: "고르기")) {
                                    ForEach(method.suggestedModels, id: \.id) { suggestion in
                                        Button(suggestion.label) { app.setCorrectionModel(suggestion.id, for: method) }
                                    }
                                }
                                .fixedSize()
                            }
                            }
                        }
                    }
                    .padding(6)
                } label: {
                    Text(String(localized: "\(method.name) 설정")).font(.headline)
                }
            }

            Text(String(localized: "전사가 끝난 뒤 잘못 알아들은 낱말만 골라 고칩니다(예: 유효설비 → 유휴설비). 문장은 다시 쓰지 않고, 고친 내용은 강의마다 보고서에 남습니다. 켜 두면 녹취록과 교안 글이 고른 서비스로 전송됩니다."))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
        }
        .padding(20)
        .onAppear(perform: loadKey)
        .onChange(of: app.correctionMethod) { _, _ in loadKey() }
    }

    private func loadKey() {
        savedKey = app.correctionKey(for: method)
        key = savedKey
    }

    private func saveKey() {
        app.setCorrectionKey(key, for: method)
        savedKey = app.correctionKey(for: method)
    }
}

private struct GlossaryPane: View {
    @ObservedObject var app: AppModel
    @State private var course = ""
    @State private var editingCourse: String?
    @State private var glossary = ""
    @State private var isWorking = false
    @State private var saved = false

    private var courseName: String {
        course.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        TextField(String(localized: "과목 이름"), text: $course)
                            .onSubmit(openCourse)
                        if !app.knownCourses.isEmpty {
                            Menu(String(localized: "과목 선택")) {
                                ForEach(app.knownCourses, id: \.self) { known in
                                    Button(known) {
                                        course = known
                                        openCourse()
                                    }
                                }
                            }
                            .fixedSize()
                        }
                        Button(String(localized: "열기"), action: openCourse)
                            .disabled(courseName.isEmpty || isWorking)
                    }
                    .disabled(isWorking)

                    TextEditor(text: $glossary)
                        .font(.body.monospaced())
                        .padding(3)
                        .border(Color.secondary.opacity(0.3))
                        .frame(height: 220)
                        .disabled(editingCourse != courseName || isWorking)
                        .accessibilityLabel(String(localized: "용어집"))

                    HStack {
                        Text(String(localized: "한 줄에 한 낱말"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if saved && editingCourse == courseName {
                            Text(String(localized: "저장됨")).foregroundStyle(.secondary)
                        }
                        Button(String(localized: "용어집 저장"), action: saveGlossary)
                            .disabled(editingCourse != courseName || isWorking)
                    }
                }
                .padding(6)
            } label: {
                Text(String(localized: "과목별 용어집")).font(.headline)
            }

            Text(String(localized: "과목에서 자주 나오는 낱말을 적어 두면 전사할 때 그 낱말을 더 잘 알아듣습니다."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .onChange(of: glossary) { _, _ in saved = false }
    }

    private func openCourse() {
        let name = courseName
        guard !name.isEmpty, !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                glossary = try await app.loadGlossary(name)
                editingCourse = name
                saved = false
            } catch {
                app.message = error.localizedDescription
            }
        }
    }

    private func saveGlossary() {
        guard let name = editingCourse, name == courseName, !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await app.saveGlossary(glossary, course: name)
                saved = true
            } catch {
                app.message = error.localizedDescription
            }
        }
    }
}

private struct StoragePane: View {
    @ObservedObject var app: AppModel
    @State private var storageToClear: StorageKind?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox {
                VStack(spacing: 0) {
                    storageRow(String(localized: "전사 결과"), String(localized: "교정 전 전사와 보고서 포함 · \(app.results.count)개"),
                               app.storage.results, clears: .results)
                    Divider()
                    storageRow(String(localized: "교안"), String(localized: "넣어 둔 PDF 와 읽어 둔 글자 · \(app.slideNames.count)개"),
                               app.storage.slides, clears: .slides)
                    Divider()
                    storageRow(String(localized: "전사 모델"), String(localized: "전사 모델 탭에서 하나씩 지웁니다"), app.storage.models, clears: nil)
                    if app.storage.leftovers > 0 {
                        Divider()
                        storageRow(String(localized: "예전 버전이 남긴 파일"), String(localized: "지금은 쓰지 않는 옛 모델"), app.storage.leftovers, clears: .leftovers)
                    }
                    Divider()
                    HStack {
                        Text(String(localized: "강의 MP3 는 앱이 따로 복사해 두지 않습니다. 원래 있던 자리의 파일을 읽기만 합니다."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(String(localized: "Finder 에서 보기")) { NSWorkspace.shared.open(app.storageFolder) }
                    }
                    .padding(6)
                }
            } label: {
                Text(String(localized: "저장 공간")).font(.headline)
            }

            GroupBox {
                HStack {
                    Text(app.copyFolder?.path ?? String(localized: "지정 안 함"))
                        .foregroundStyle(app.copyFolder == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(app.copyFolder?.path ?? "")
                    Spacer()
                    Button(String(localized: "선택…"), action: chooseCopyFolder)
                    Button(String(localized: "해제")) { app.copyFolder = nil }
                        .disabled(app.copyFolder == nil)
                }
                .padding(6)
            } label: {
                Text(String(localized: "결과를 복사할 폴더")).font(.headline)
            }
        }
        .padding(20)
        .task { await app.refreshStorage() }
        .onChange(of: app.modelStates) { _, _ in Task { await app.refreshStorage() } }
        .onChange(of: app.results) { _, _ in Task { await app.refreshStorage() } }
        .onChange(of: app.slideNames) { _, _ in Task { await app.refreshStorage() } }
        .confirmationDialog(
            clearTitle(storageToClear),
            isPresented: Binding(get: { storageToClear != nil }, set: { if !$0 { storageToClear = nil } }),
            presenting: storageToClear
        ) { kind in
            Button(String(localized: "비우기"), role: .destructive) { Task { await app.clearStorage(kind) } }
        } message: { kind in
            Text(clearMessage(kind))
        }
    }

    private func storageRow(_ title: String, _ note: String, _ bytes: Int64, clears kind: StorageKind?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text(StorageUsage.text(bytes))
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if let kind {
                Button(String(localized: "비우기…"), role: .destructive) { storageToClear = kind }
                    .disabled(bytes == 0 || app.workingWithResults)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
    }

    private func clearTitle(_ kind: StorageKind?) -> String {
        switch kind {
        case .results: return String(localized: "전사 결과를 전부 지울까요?")
        case .slides: return String(localized: "넣어 둔 교안을 전부 지울까요?")
        case .leftovers: return String(localized: "예전 버전이 남긴 파일을 지울까요?")
        case nil: return ""
        }
    }

    private func clearMessage(_ kind: StorageKind) -> String {
        switch kind {
        case .results: return String(localized: "결과 \(app.results.count)개와 교정 전 전사, 보고서가 지워집니다. 복사할 폴더에 둔 사본은 그대로입니다. 되돌릴 수 없습니다.")
        case .slides: return String(localized: "교안 \(app.slideNames.count)개가 앱에서 지워집니다. 원본 PDF 는 그대로입니다.")
        case .leftovers: return String(localized: "지금 앱은 이 파일을 쓰지 않습니다.")
        }
    }

    private func chooseCopyFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = app.copyFolder
        panel.begin { response in
            if response == .OK { app.copyFolder = panel.url }
        }
    }
}

/// One model: choose it for transcription on the left, get or remove its file on the right.
private struct ModelRow: View {
    @ObservedObject var app: AppModel
    let model: SpeechModel
    let delete: () -> Void

    private var state: ModelState { app.modelStates[model] ?? .missing }
    private var isChosen: Bool { app.model == model }

    var body: some View {
        HStack(spacing: 10) {
            Button { app.model = model } label: {
                HStack(spacing: 10) {
                    Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(isChosen ? Color.accentColor : .secondary)
                        .imageScale(.large)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(model.name).fontWeight(isChosen ? .semibold : .regular)
                            if model == .turbo {
                                Text(String(localized: "권장"))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        Text(detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "\(model.name) 사용"))
            .accessibilityAddTraits(isChosen ? .isSelected : [])

            switch state {
            case .missing:
                Button(String(localized: "받기")) { app.downloadModel(model) }
            case .downloading(let fraction):
                ProgressView(value: fraction ?? 0)
                    .frame(width: 90)
                Text(fraction.map { "\(Int($0 * 100))%" } ?? "…")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
                Button(String(localized: "취소")) { app.cancelDownload(model) }
                    .disabled(app.isInUse(model))
                    .help(app.isInUse(model) ? String(localized: "이 모델을 기다리는 강의가 있습니다") : "")
            case .ready:
                Label(String(localized: "받음"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
                Button(String(localized: "지우기"), role: .destructive, action: delete)
                    .disabled(app.isInUse(model))
                    .help(app.isInUse(model) ? String(localized: "지금 전사에 쓰는 중입니다") : "")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
    }

    private var detail: String {
        let base = "\(model.size) · \(model.note)"
        return isChosen && state == .missing ? base + String(localized: " · 전사를 시작하면 받습니다") : base
    }
}

/// One way of correcting, with whether it is ready to use.
private struct MethodRow: View {
    @ObservedObject var app: AppModel
    let method: CorrectionMethod

    private var isChosen: Bool { app.correctionMethod == method }

    var body: some View {
        Button { app.correctionMethod = method } label: {
            HStack(spacing: 10) {
                Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isChosen ? Color.accentColor : .secondary)
                    .imageScale(.large)
                VStack(alignment: .leading, spacing: 2) {
                    Text(method.name).fontWeight(isChosen ? .semibold : .regular)
                    Text(method.note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let readiness {
                    Label(readiness.text, systemImage: readiness.ready ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(readiness.ready ? .green : .orange)
                        .font(.callout)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var readiness: (text: String, ready: Bool)? {
        if method.usesKey {
            return app.correctionKey(for: method).isEmpty ? (String(localized: "키 필요"), false) : (String(localized: "키 있음"), true)
        }
        if let command = method.command {
            return InstalledCommand.find(command) == nil ? (String(localized: "\(command) 설치 필요"), false) : (String(localized: "설치됨"), true)
        }
        return nil
    }
}
