import AppKit
import SwiftUI

struct PreferencesView: View {
    @ObservedObject var app: AppModel
    @State private var course = ""
    @State private var editingCourse: String?
    @State private var glossary = ""
    @State private var isWorking = false
    @State private var saved = false
    @State private var modelToDelete: SpeechModel?
    @State private var storageToClear: StorageKind?

    private var courseName: String {
        course.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox {
                    VStack(spacing: 0) {
                        ForEach(SpeechModel.allCases) { model in
                            if model != SpeechModel.allCases.first { Divider() }
                            ModelRow(app: app, model: model) { modelToDelete = model }
                        }
                    }
                } label: {
                    Text("전사 모델").font(.headline)
                }

                GroupBox {
                    HStack {
                        Text(app.copyFolder?.path ?? "지정 안 함")
                            .foregroundStyle(app.copyFolder == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(app.copyFolder?.path ?? "")
                        Spacer()
                        Button("선택…", action: chooseCopyFolder)
                        Button("해제") { app.copyFolder = nil }
                            .disabled(app.copyFolder == nil)
                    }
                    .padding(6)
                } label: {
                    Text("결과를 복사할 폴더").font(.headline)
                }

                GroupBox {
                    VStack(spacing: 0) {
                        storageRow("전사 결과", "교정 전 전사와 보고서 포함 · \(app.results.count)개",
                                   app.storage.results, clears: .results)
                        Divider()
                        storageRow("교안", "넣어 둔 PDF 와 읽어 둔 글자 · \(app.slideNames.count)개",
                                   app.storage.slides, clears: .slides)
                        Divider()
                        storageRow("전사 모델", "위 목록에서 하나씩 지웁니다", app.storage.models, clears: nil)
                        if app.storage.leftovers > 0 {
                            Divider()
                            storageRow("예전 버전이 남긴 파일", "지금은 쓰지 않는 옛 모델", app.storage.leftovers, clears: .leftovers)
                        }
                        Divider()
                        HStack {
                            Text("강의 MP3 는 앱이 따로 복사해 두지 않습니다. 원래 있던 자리의 파일을 읽기만 합니다.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button("Finder 에서 보기") { NSWorkspace.shared.open(app.storageFolder) }
                        }
                        .padding(6)
                    }
                } label: {
                    Text("저장 공간").font(.headline)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("과목 이름", text: $course)
                                .onSubmit(openCourse)
                            if !app.knownCourses.isEmpty {
                                Menu("과목 선택") {
                                    ForEach(app.knownCourses, id: \.self) { known in
                                        Button(known) {
                                            course = known
                                            openCourse()
                                        }
                                    }
                                }
                                .fixedSize()
                            }
                            Button("열기", action: openCourse)
                                .disabled(courseName.isEmpty || isWorking)
                        }
                        .disabled(isWorking)

                        TextEditor(text: $glossary)
                            .font(.body.monospaced())
                            .padding(3)
                            .border(Color.secondary.opacity(0.3))
                            .frame(height: 110)
                            .disabled(editingCourse != courseName || isWorking)
                            .accessibilityLabel("용어집")

                        HStack {
                            Text("한 줄에 한 낱말")
                                .foregroundStyle(.secondary)
                            Spacer()
                            if saved && editingCourse == courseName {
                                Text("저장됨").foregroundStyle(.secondary)
                            }
                            Button("용어집 저장", action: saveGlossary)
                                .disabled(editingCourse != courseName || isWorking)
                        }
                    }
                    .padding(6)
                } label: {
                    Text("과목별 용어집").font(.headline)
                }
            }
            .padding(8)
        }
        .onChange(of: glossary) { _, _ in saved = false }
        .task { await app.refreshStorage() }
        .onChange(of: app.modelStates) { _, _ in Task { await app.refreshStorage() } }
        .confirmationDialog(
            clearTitle(storageToClear),
            isPresented: Binding(get: { storageToClear != nil }, set: { if !$0 { storageToClear = nil } }),
            presenting: storageToClear
        ) { kind in
            Button("비우기", role: .destructive) { Task { await app.clearStorage(kind) } }
        } message: { kind in
            Text(clearMessage(kind))
        }
        .confirmationDialog(
            "\(modelToDelete?.name ?? "") 모델을 지울까요?",
            isPresented: Binding(get: { modelToDelete != nil }, set: { if !$0 { modelToDelete = nil } }),
            presenting: modelToDelete
        ) { model in
            Button("지우기", role: .destructive) { app.deleteModel(model) }
        } message: { model in
            Text("\(model.size)가 비워집니다. 다시 쓰려면 새로 받아야 합니다.")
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
                Button("비우기…", role: .destructive) { storageToClear = kind }
                    .disabled(bytes == 0 || app.workingWithResults)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
    }

    private func clearTitle(_ kind: StorageKind?) -> String {
        switch kind {
        case .results: return "전사 결과를 전부 지울까요?"
        case .slides: return "넣어 둔 교안을 전부 지울까요?"
        case .leftovers: return "예전 버전이 남긴 파일을 지울까요?"
        case nil: return ""
        }
    }

    private func clearMessage(_ kind: StorageKind) -> String {
        switch kind {
        case .results: return "결과 \(app.results.count)개와 교정 전 전사, 보고서가 지워집니다. 복사할 폴더에 둔 사본은 그대로입니다. 되돌릴 수 없습니다."
        case .slides: return "교안 \(app.slideNames.count)개가 앱에서 지워집니다. 원본 PDF 는 그대로입니다."
        case .leftovers: return "지금 앱은 이 파일을 쓰지 않습니다."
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
                                Text("권장")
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
            .accessibilityLabel("\(model.name) 사용")
            .accessibilityAddTraits(isChosen ? .isSelected : [])

            switch state {
            case .missing:
                Button("받기") { app.downloadModel(model) }
            case .downloading(let fraction):
                ProgressView(value: fraction ?? 0)
                    .frame(width: 90)
                Text(fraction.map { "\(Int($0 * 100))%" } ?? "…")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
                Button("취소") { app.cancelDownload(model) }
                    .disabled(app.isInUse(model))
                    .help(app.isInUse(model) ? "이 모델을 기다리는 강의가 있습니다" : "")
            case .ready:
                Label("받음", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.callout)
                Button("지우기", role: .destructive, action: delete)
                    .disabled(app.isInUse(model))
                    .help(app.isInUse(model) ? "지금 전사에 쓰는 중입니다" : "")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
    }

    private var detail: String {
        let base = "\(model.size) · \(model.note)"
        return isChosen && state == .missing ? base + " · 전사를 시작하면 받습니다" : base
    }
}
