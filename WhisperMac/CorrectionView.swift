import AppKit
import SwiftUI

struct CorrectionView: View {
    @ObservedObject var app: AppModel
    @State private var key = ""
    @State private var savedKey = ""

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
                                TextField("", text: Binding(
                                    get: { app.correctionModel(for: method) },
                                    set: { app.setCorrectionModel($0, for: method) }
                                ), prompt: Text(method.defaultModel.isEmpty ? "도구의 기본 모델" : "\(method.defaultModel) (기본)"))
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel("모델")
                            }
                        }
                        .padding(6)
                    } label: {
                        Text("\(method.name) 설정").font(.headline)
                    }

                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(app.slidesFolder?.path ?? "지정 안 함")
                                    .foregroundStyle(app.slidesFolder == nil ? .secondary : .primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(app.slidesFolder?.path ?? "")
                                Spacer()
                                Button("선택…", action: chooseSlidesFolder)
                                Button("해제") { app.slidesFolder = nil }
                                    .disabled(app.slidesFolder == nil)
                            }
                            Text("""
                            교안 PDF 를 같이 보여 주면 전문 용어를 더 잘 고칩니다. 녹음 파일 옆과 이 폴더(하위 폴더 포함)에서 \
                            찾고, 이름이 녹음과 같거나 과목 이름 뒤에 "주차-강" 숫자가 오면 됩니다(예: 마케팅관리론1-2.pdf). \
                            없으면 문맥만으로 고칩니다.
                            """)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(6)
                    } label: {
                        Text("교안 폴더").font(.headline)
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
