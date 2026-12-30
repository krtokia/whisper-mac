import AppKit
import SwiftUI

@main
@MainActor
struct WhisperMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppModel()
    @AppStorage("selectedTab") private var tab = "queue"

    var body: some Scene {
        Window("WhisperMac", id: "main") {
            Group {
                switch tab {
                case "results": ResultsView(app: app)
                case "slides": SlidesView(app: app)
                default: QueueView(app: app)
                }
            }
            .padding(12)
            .frame(minWidth: 610, minHeight: 420)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker(String(localized: "보기"), selection: $tab) {
                        Text(String(localized: "대기열")).tag("queue")
                        Text(String(localized: "결과")).tag("results")
                        Text(String(localized: "교안")).tag("slides")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { app.chooseFiles() } label: {
                        Label(String(localized: "파일 추가"), systemImage: "plus")
                    }
                    .help(String(localized: "강의 MP3 나 교안 PDF 추가 (⌘O)"))
                }
            }
            .task {
                if !["queue", "results", "slides"].contains(tab) { tab = "queue" }
                AppDelegate.isWorking = { app.isWorking }
                AppDelegate.receive { app.enqueue($0) }
                await app.activate()
            }
            .alert(String(localized: "작업을 완료할 수 없습니다"), isPresented: Binding(
                get: { app.message != nil },
                set: { if !$0 { app.message = nil } }
            )) {
                Button(String(localized: "확인")) { app.message = nil }
            } message: {
                Text(app.message ?? "")
            }
        }
        .defaultSize(width: 760, height: 540)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(String(localized: "파일 추가…")) { app.chooseFiles() }
                    .keyboardShortcut("o")
                Divider()
                Button(String(localized: "결과 폴더 열기")) { app.openResultsFolder() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                Button(String(localized: "끝난 항목 지우기")) { app.clearFinished() }
                    .keyboardShortcut("k")
                    .disabled(!app.jobs.contains { $0.status.isFinished })
            }
            CommandGroup(before: .toolbar) {
                Button(String(localized: "대기열")) { tab = "queue" }.keyboardShortcut("1")
                Button(String(localized: "결과")) { tab = "results" }.keyboardShortcut("2")
                Button(String(localized: "교안")) { tab = "slides" }.keyboardShortcut("3")
                Divider()
            }
            CommandGroup(replacing: .help) {}
        }

        Settings {
            SettingsView(app: app)
        }
    }
}

/// Asks before quitting in the middle of a lecture.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var isWorking: () -> Bool = { false }
    private static var open: (([URL]) -> Void)?
    private static var waiting: [URL] = []

    /// Sets where files opened with the app go, and hands over any that arrived before the window was ready.
    static func receive(_ open: @escaping ([URL]) -> Void) {
        self.open = open
        if !waiting.isEmpty { open(waiting) }
        waiting = []
    }

    /// Lectures and slides dropped on the Dock icon or opened with the app from Finder.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let open = Self.open { open(urls) } else { Self.waiting += urls }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Leaves without running the C++ teardown at exit: whisper.cpp's Metal backend aborts there while a
    /// model is still loaded, which showed a crash report on every quit after a transcription.
    func applicationWillTerminate(_ notification: Notification) {
        UserDefaults.standard.synchronize()
        _exit(0)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Self.isWorking() else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "전사가 진행 중입니다. 끝낼까요?")
        alert.informativeText = String(localized: "하던 강의는 다음에 앱을 열 때 처음부터 다시 전사합니다.")
        alert.addButton(withTitle: String(localized: "끝내기"))
        alert.addButton(withTitle: String(localized: "계속 전사"))
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}
