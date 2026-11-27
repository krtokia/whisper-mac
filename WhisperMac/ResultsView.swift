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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("파일 이름 검색", text: $query, prompt: Text("파일 이름 검색 (예를 들어 13주차)"))
                    .accessibilityLabel("파일 이름 검색")
                Button("검색된 것 전부") { selection = Set(visibleResults) }
                    .disabled(visibleResults.isEmpty)
            }

            if visibleResults.isEmpty {
                ContentUnavailableView(query.isEmpty ? "저장된 결과가 없습니다" : "검색 결과가 없습니다",
                                       systemImage: query.isEmpty ? "doc.text" : "magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(visibleResults, id: \.self, selection: $selection) { name in
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(name)
                        .tag(name)
                }
            }

            HStack {
                Text("\(visibleResults.count)개 · \(selection.count)개 선택")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("고른 결과 지우기") { deleteRequest = .selected(selection) }
                    .disabled(selection.isEmpty || app.workingWithResults)
                Button("전부 지우기") { deleteRequest = .all }
                    .disabled(app.results.isEmpty || app.workingWithResults)
                Button("ZIP 내보내기…", action: exportSelection)
                    .disabled(selection.isEmpty || app.workingWithResults)
            }
        }
        .padding(8)
        .onChange(of: visibleResults) { _, results in
            selection.formIntersection(results)
        }
        .alert(item: $deleteRequest) { request in
            Alert(
                title: Text(request.title),
                message: Text("전사 결과와 함께 1차 전사 및 품질 보고서도 삭제합니다."),
                primaryButton: .destructive(Text("지우기")) {
                    Task { await app.delete(request.selection) }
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

private enum DeleteRequest: Identifiable {
    case selected(Set<String>)
    case all

    var id: String { title }

    var title: String {
        switch self {
        case .selected(let names): return "고른 결과 \(names.count)개를 지울까요?"
        case .all: return "저장된 결과를 전부 지울까요?"
        }
    }

    var selection: Set<String>? {
        switch self {
        case .selected(let names): return names
        case .all: return nil
        }
    }
}
