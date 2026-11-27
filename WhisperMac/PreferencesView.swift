import AppKit
import SwiftUI

struct PreferencesView: View {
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
        VStack(alignment: .leading, spacing: 14) {
            Form {
                Picker("기본 모델", selection: $app.model) {
                    ForEach(SpeechModel.allCases) { model in
                        Text(model.rawValue).tag(model)
                    }
                }

                LabeledContent("복사할 폴더") {
                    HStack {
                        Text(app.copyFolder?.path ?? "지정 안 함")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(app.copyFolder?.path ?? "")
                        Button("선택…", action: chooseCopyFolder)
                        Button("해제") { app.copyFolder = nil }
                            .disabled(app.copyFolder == nil)
                    }
                }

                Toggle("large-v3로 추가 재전사 (준비 중)", isOn: .constant(false))
                    .disabled(true)
                Toggle("agy 후처리 (꺼짐)", isOn: .constant(false))
                    .disabled(true)
            }

            Divider()

            Text("과목별 용어집").font(.headline)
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
                .frame(minHeight: 90)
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
        .padding(8)
        .onChange(of: glossary) { _, _ in saved = false }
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
