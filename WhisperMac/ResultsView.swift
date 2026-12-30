import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ResultsView: View {
    @ObservedObject var app: AppModel
    @State private var query = ""
    @State private var selection: Set<String> = []
    @State private var deleteRequest: DeleteRequest?

    private var visibleResults: [String] {
        query.isEmpty ? app.results : app.results.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("이름으로 찾기", text: $query, prompt: Text("이름으로 찾기 (예: 13주차)"))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("이름으로 찾기")
                Button("전부 선택") { selection = Set(visibleResults) }
                    .disabled(visibleResults.isEmpty)
            }

            if visibleResults.isEmpty {
                ContentUnavailableView(
                    query.isEmpty ? "저장된 결과가 없습니다" : "찾는 이름이 없습니다",
                    systemImage: query.isEmpty ? "doc.text" : "magnifyingglass",
                    description: Text(query.isEmpty ? "대기열에 강의를 넣으면 전사가 끝난 뒤 여기에 모입니다." : "")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(visibleResults, id: \.self, selection: $selection) { name in
                    let level = CorrectionLevel(note: app.resultNotes[name])
                    HStack(spacing: 8) {
                        Circle()
                            .fill(level?.color ?? Color.secondary.opacity(0.3))
                            .frame(width: 9, height: 9)
                        Text(String(name.dropLast(4)))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if let caption = level?.caption {
                            Text(caption)
                                .font(.callout)
                                .foregroundStyle(level?.color ?? .secondary)
                        }
                    }
                    .help(app.resultNotes[name].map { "낱말 교정: " + $0 } ?? "교정 기록이 없는 예전 결과")
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(level?.caption ?? (level == nil ? "교정 기록 없음" : "교안으로 교정함"))
                    .tag(name)
                }
                .contextMenu(forSelectionType: String.self) { names in
                    if !names.isEmpty {
                        Button("열기") { names.forEach(app.openResult) }
                        Button("Finder 에서 보기") { app.revealResults(names) }
                        Divider()
                        Button("지우기…", role: .destructive) { deleteRequest = DeleteRequest(names: names) }
                    }
                } primaryAction: { names in
                    names.forEach(app.openResult)
                }
            }

            HStack {
                Text(selection.isEmpty ? "\(visibleResults.count)개" : "\(visibleResults.count)개 중 \(selection.count)개 선택")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("지우기…", role: .destructive) { deleteRequest = DeleteRequest(names: selection) }
                    .disabled(selection.isEmpty || app.workingWithResults)
                Button("Finder 에서 보기") { app.revealResults(selection) }
                    .disabled(selection.isEmpty)
                Button("ZIP 으로 내보내기…", action: exportSelection)
                    .disabled(selection.isEmpty || app.workingWithResults)
                Button("열기") { selection.forEach(app.openResult) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection.isEmpty)
            }
        }
        .padding(8)
        .onChange(of: visibleResults) { _, results in
            selection.formIntersection(results)
        }
        .alert(item: $deleteRequest) { request in
            Alert(
                title: Text("고른 결과 \(request.names.count)개를 지울까요?"),
                message: Text("교정 전 전사와 품질 보고서도 함께 지웁니다. 되돌릴 수 없습니다."),
                primaryButton: .destructive(Text("지우기")) {
                    Task { await app.delete(request.names) }
                },
                secondaryButton: .cancel(Text("취소"))
            )
        }
    }

    private func exportSelection() {
        let selected = selection.intersection(visibleResults)
        guard !selected.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "WhisperMac.zip"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await app.export(selected, to: url) }
        }
    }
}

private struct DeleteRequest: Identifiable {
    let id = UUID()
    let names: Set<String>
}
