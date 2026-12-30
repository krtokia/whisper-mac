import SwiftUI
import WhisperCore
import UniformTypeIdentifiers

struct QueueView: View {
    @ObservedObject var app: AppModel
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 10) {
            if app.jobs.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 40))
                        .foregroundStyle(isDropTarget ? Color.accentColor : .secondary)
                    Text(String(localized: "강의 MP3 를 여기에 끌어다 놓으세요"))
                        .font(.title3)
                    Text(String(localized: "여러 개를 한꺼번에 넣으면 차례로 전사합니다. 교안 PDF 도 같이 넣을 수 있습니다."))
                        .foregroundStyle(.secondary)
                    Button(String(localized: "파일 고르기…")) { app.chooseFiles() }
                        .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(isDropTarget ? Color.accentColor.opacity(0.10) : Color.secondary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isDropTarget ? Color.accentColor : Color.secondary.opacity(0.35),
                                      style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                )
            } else {
                HStack {
                    Text(summary)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Button(String(localized: "끝난 항목 지우기")) { app.clearFinished() }
                        .disabled(!app.jobs.contains { $0.status.isFinished })
                }

                List(app.jobs) { job in
                    JobRow(app: app, job: job)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: isDropTarget ? 2 : 0)
                )
            }

            HStack(spacing: 6) {
                SettingsLink {
                    Label(setup, systemImage: "gearshape")
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help(String(localized: "설정 열기 (⌘,)"))
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self, action: { urls, _ in
            app.enqueue(urls)
        }, isTargeted: { isDropTarget = $0 })
        .padding(8)
    }

    private var summary: String {
        let finished = app.jobs.filter(\.status.isFinished).count
        return String(localized: "\(app.jobs.count)개 중 \(finished)개 끝남")
    }

    /// What the next lecture will be transcribed and corrected with.
    private var setup: String {
        let model = String(localized: "모델 \(app.model.name)") + (app.modelStates[app.model] == .ready ? "" : String(localized: " (시작할 때 \(app.model.size) 받음)"))
        let correction = app.correctionMethod == .off ? String(localized: "낱말 교정 끔") : String(localized: "낱말 교정 \(app.correctionMethod.name)")
        return model + "  ·  " + correction
    }
}

private struct JobRow: View {
    @ObservedObject var app: AppModel
    let job: Job

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.url.deletingPathExtension().lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(job.url.path)
                Text([job.status.label, job.outcome].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if let fraction = job.status.fraction {
                    ProgressView(value: fraction)
                } else if job.status.isWorking {
                    ProgressView().progressViewStyle(.linear)
                }
                if app.correctionMethod != .off, job.status.canChooseSlides {
                    slideMenu
                }
                if let detail = job.status.detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(job.status.isFailure ? .red : .orange)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if job.status.canCancel {
                Button(String(localized: "취소")) { app.cancel(job.id) }
            } else if job.status.isCompleted {
                Button(String(localized: "결과 열기")) { app.openResult(for: job.url) }
            } else if job.status.canRetry {
                Button(String(localized: "다시 시도")) { app.retry(job.id) }
            }
        }
        .padding(.vertical, 5)
    }

    private var slideMenu: some View {
        let matched = SlideMatch.pick(app.slideNames, for: job.url)
        let current = app.slideName(for: job)
        return Menu {
            Picker(String(localized: "교안"), selection: Binding(get: { job.slide }, set: { app.setSlide($0, for: job.id) })) {
                Text(matched.map { String(localized: "자동 · \(String($0.dropLast(4)))") } ?? String(localized: "자동 · 전사한 뒤 내용이 맞는 교안")).tag(SlideChoice.automatic)
                Text(String(localized: "교안 없이")).tag(SlideChoice.none)
                Divider()
                ForEach(app.slideNames, id: \.self) { name in
                    Text(String(name.dropLast(4))).tag(SlideChoice.named(name))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(current.map { String(localized: "교안 \(String($0.dropLast(4)))") }
                    ?? (job.slide == .automatic && !app.slideNames.isEmpty ? String(localized: "교안 자동 · 내용으로 찾음") : String(localized: "교안 없음")),
                  systemImage: "doc.richtext")
                .font(.callout)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(String(localized: "이 강의의 낱말 교정에 함께 보여 줄 교안"))
    }

    @ViewBuilder private var icon: some View {
        switch job.status {
        case .waiting:
            Image(systemName: "clock").foregroundStyle(.secondary)
        case .completed(nil):
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .completed(.some):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .cancelled:
            Image(systemName: "slash.circle").foregroundStyle(.secondary)
        default:
            ProgressView().controlSize(.small)
        }
    }
}
