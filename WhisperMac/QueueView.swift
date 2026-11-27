import SwiftUI
import UniformTypeIdentifiers

struct QueueView: View {
    @ObservedObject var app: AppModel
    @State private var isDropTarget = false
    @State private var isChoosingFiles = false

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("MP3 파일을 끌어다 놓으세요", systemImage: "arrow.down.doc")
                Spacer()
                Button("파일 추가…") { isChoosingFiles = true }
            }
            .padding(12)
            .background(isDropTarget ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 8))

            if app.jobs.isEmpty {
                ContentUnavailableView("대기열이 비어 있습니다", systemImage: "waveform")
                    .frame(maxHeight: .infinity)
            } else {
                List(app.jobs) { job in
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.url.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(job.url.path)
                            Text(job.status.label)
                                .foregroundStyle(.secondary)
                            if let detail = job.status.detail {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            if case .model(.downloading(let fraction)) = job.status {
                                if let fraction {
                                    ProgressView(value: fraction) {
                                        Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                                    }
                                } else {
                                    ProgressView().progressViewStyle(.linear)
                                }
                            }
                        }
                        Spacer()
                        if job.status.canCancel {
                            Button("취소") { app.cancel(job.id) }
                                .buttonStyle(.borderless)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self, action: { urls, _ in
            app.enqueue(urls)
        }, isTargeted: { isDropTarget = $0 })
        .fileImporter(isPresented: $isChoosingFiles, allowedContentTypes: [.mp3], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): app.enqueue(urls)
            case .failure(let error): app.message = error.localizedDescription
            }
        }
        .padding(8)
    }
}
