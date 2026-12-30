import SwiftUI

@main
@MainActor
struct WhisperMacApp: App {
    @StateObject private var app = AppModel()
    @AppStorage("selectedTab") private var tab = "queue"

    var body: some Scene {
        Window("WhisperMac", id: "main") {
            TabView(selection: $tab) {
                QueueView(app: app)
                    .tabItem { Label("대기열", systemImage: "waveform") }
                    .tag("queue")
                ResultsView(app: app)
                    .tabItem { Label("결과", systemImage: "doc.text") }
                    .tag("results")
                CorrectionView(app: app)
                    .tabItem { Label("교정", systemImage: "text.badge.checkmark") }
                    .tag("correction")
                PreferencesView(app: app)
                    .tabItem { Label("설정", systemImage: "gearshape") }
                    .tag("settings")
            }
            .padding(12)
            .frame(minWidth: 610, minHeight: 420)
            .task { await app.activate() }
            .alert("작업을 완료할 수 없습니다", isPresented: Binding(
                get: { app.message != nil },
                set: { if !$0 { app.message = nil } }
            )) {
                Button("확인") { app.message = nil }
            } message: {
                Text(app.message ?? "")
            }
        }
        .defaultSize(width: 760, height: 540)
    }
}
