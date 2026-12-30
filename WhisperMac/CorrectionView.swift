import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CorrectionView: View {
    @ObservedObject var app: AppModel
    @State private var key = ""
    @State private var savedKey = ""
    @State private var isChoosingSlides = false

    private var method: CorrectionMethod { app.correctionMethod }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox {
                    VStack(spacing: 0) {
                        ForEach(CorrectionMethod.allCases) { choice in
                            if choice != .off { Divider() }
                            MethodRow(app: app, method: choice)
                        }
                    }
                } label: {
                    Text("낱말 교정").font(.headline)
                }

                if method != .off {
                    GroupBox {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                            if method.usesKey {
                                GridRow {
                                    Text("API 키")
                                    HStack {
                                        SecureField("키를 붙여 넣으세요", text: $key)
                                            .textFieldStyle(.roundedBorder)
                                            .onSubmit(saveKey)
                                            .accessibilityLabel("API 키")
                                        Button(key == savedKey && !key.isEmpty ? "저장됨" : "저장", action: saveKey)
                                            .disabled(key == savedKey)
                                    }
                                }
                            }
                            GridRow {
                                Text("모델")
                                HStack {
                                TextField("", text: Binding(
                                    get: { app.correctionModel(for: method) },
                                    set: { app.setCorrectionModel($0, for: method) }
                                ), prompt: Text(method.defaultModel.isEmpty ? "도구의 기본 모델" : "\(method.defaultModel) (기본)"))
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel("모델")
                                if !method.suggestedModels.isEmpty {
                                    Menu("고르기") {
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
                        Text("\(method.name) 설정").font(.headline)
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(app.slideNames, id: \.self) { name in
                                HStack {
                                    Image(systemName: "doc.richtext").foregroundStyle(.secondary)
                                    Text(String(name.dropLast(4)))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(name)
                                    Spacer()
                                    if app.slidesBeingRead.contains(name) {
                                        ProgressView().controlSize(.small)
                                        Text("글자 읽는 중").font(.callout).foregroundStyle(.secondary)
                                    } else if !app.isSlideRead(name) {
                                        Label("읽지 못함", systemImage: "exclamationmark.circle")
                                            .font(.callout).foregroundStyle(.orange)
                                    }
                                    Button("지우기", role: .destructive) { app.removeSlide(name) }
                                        .disabled(app.slidesBeingRead.contains(name))
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                                Divider()
                            }
                            HStack {
                                Text(app.slideNames.isEmpty
                                     ? "넣은 교안이 없습니다. 없어도 문맥만으로 고칩니다."
                                     : "이름이 강의와 맞으면 자동으로 짝지어지고, 대기열에서 강의마다 바꿀 수 있습니다.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                                Button("PDF 추가…") { isChoosingSlides = true }
                            }
                            .padding(6)
                        }
                    } label: {
                        Text("교안").font(.headline)
                    }
                }

                Text("""
                전사가 끝난 뒤 잘못 알아들은 낱말만 골라 고칩니다(예: 유효설비 → 유휴설비). 문장은 다시 쓰지 않고, \
                고친 내용은 강의마다 보고서에 남습니다. 켜 두면 녹취록과 교안 글이 고른 서비스로 전송됩니다.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
            }
            .padding(8)
        }
        .fileImporter(isPresented: $isChoosingSlides, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): app.addSlides(urls)
            case .failure(let error): app.message = error.localizedDescription
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            app.addSlides(urls)
            return true
        }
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
            return app.correctionKey(for: method).isEmpty ? ("키 필요", false) : ("키 있음", true)
        }
        if let command = method.command {
            return InstalledCommand.find(command) == nil ? ("\(command) 설치 필요", false) : ("설치됨", true)
        }
        return nil
    }
}
