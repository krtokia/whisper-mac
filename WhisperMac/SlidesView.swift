import SwiftUI

/// The slide PDFs kept in the app, shown to the correction step next to each lecture.
struct SlidesView: View {
    @ObservedObject var app: AppModel
    @State private var selection: Set<String> = []
    @State private var isDropTarget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if app.correctionMethod == .off {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.orange)
                    Text(String(localized: "낱말 교정이 꺼져 있어 교안을 쓰지 않습니다."))
                    Spacer()
                    SettingsLink { Text(String(localized: "설정 열기…")) }
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            if app.slideNames.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "넣은 교안이 없습니다"), systemImage: "doc.richtext")
                } description: {
                    Text(String(localized: "교안 PDF 를 여기에 끌어다 놓으세요. 없어도 낱말 교정은 문맥만으로 합니다."))
                } actions: {
                    Button(String(localized: "PDF 추가…")) { app.chooseFiles(slidesOnly: true) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(app.slideNames, id: \.self, selection: $selection) { name in
                    HStack {
                        Image(systemName: "doc.richtext").foregroundStyle(.secondary)
                        Text(String(name.dropLast(4)))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(name)
                        Spacer()
                        if app.slidesBeingRead.contains(name) {
                            ProgressView().controlSize(.small)
                            Text(String(localized: "글자 읽는 중")).font(.callout).foregroundStyle(.secondary)
                        } else if !app.isSlideRead(name) {
                            Label(String(localized: "읽지 못함"), systemImage: "exclamationmark.circle")
                                .font(.callout).foregroundStyle(.orange)
                        }
                    }
                    .tag(name)
                }
                .contextMenu(forSelectionType: String.self) { names in
                    if !names.isEmpty {
                        Button(String(localized: "지우기"), role: .destructive) { remove(names) }
                    }
                }
                .onDeleteCommand { remove(selection) }
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: isDropTarget ? 2 : 0)
                )
            }

            if !app.slideNames.isEmpty {
                HStack {
                    Text(String(localized: "이름이 강의와 맞으면 자동으로 짝짓고, 안 맞으면 내용으로 찾습니다. 대기열에서 강의마다 바꿀 수 있습니다."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(String(localized: "지우기"), role: .destructive) { remove(selection) }
                        .disabled(selection.isEmpty)
                    Button(String(localized: "PDF 추가…")) { app.chooseFiles(slidesOnly: true) }
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self, action: { urls, _ in
            app.addSlides(urls)
            return true
        }, isTargeted: { isDropTarget = $0 })
        .onChange(of: app.slideNames) { _, names in selection.formIntersection(names) }
    }

    /// Slides still being read stay until the reading ends.
    private func remove(_ names: Set<String>) {
        names.subtracting(app.slidesBeingRead).forEach(app.removeSlide)
    }
}
