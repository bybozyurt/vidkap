import SwiftUI
import VidKapCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isShowingSetup = false

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section {
                LabeledContent("İndirme klasörü") {
                    HStack {
                        Text(preferences.downloadFolder.lastPathComponent).lineLimit(1).help(preferences.downloadFolder.path)
                        Button("Değiştir…", action: chooseFolder)
                    }
                }
                Stepper(value: $preferences.simultaneousDownloads, in: 1...6) {
                    LabeledContent("Aynı anda inen video", value: "\(preferences.simultaneousDownloads)")
                }
                Toggle(isOn: $preferences.mustPlayInQuickTime) {
                    Text("Her video QuickTime’da açılsın")
                    Text("""
                    Siteler 1440p ve 4K’yı çoğunlukla QuickTime’ın açamadığı biçimlerde verir. Açıkken bunlar indikten \
                    sonra dönüştürülür. Kapalıyken beklemezsin ama VLC gibi bir oynatıcı gerekir.
                    """)
                }
            }
            Section {
                EngineRow()
                LabeledContent("Chrome eklentisi") {
                    HStack {
                        Text(preferences.isExtensionInstalled ? "Bağlı" : "Kurulmadı")
                        Button("Kurulum adımları…") { isShowingSetup = true }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $isShowingSetup) {
            VStack(spacing: 20) {
                ExtensionSetup()
                Button("Kapat") { isShowingSetup = false }.keyboardShortcut(.cancelAction)
            }
            .padding(28)
            .frame(width: 520)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = model.preferences.downloadFolder
        panel.prompt = "Seç"
        if panel.runModal() == .OK, let folder = panel.url { model.preferences.downloadFolder = folder }
    }
}

/// yt-dlp follows changes on video sites; when a site stops working, updating it is the first thing to try.
private struct EngineRow: View {
    @State private var version: String?
    @State private var isUpdating = false
    @State private var outcome: String?

    var body: some View {
        LabeledContent {
            HStack {
                if isUpdating { ProgressView().controlSize(.small) }
                Text(version ?? "—").monospacedDigit()
                Button("Güncelle") { Task { await update() } }.disabled(isUpdating || version == nil)
            }
        } label: {
            Text("İndirme motoru (yt-dlp)")
            Text(outcome ?? "Bir site çalışmayı bırakırsa önce bunu güncelle.")
        }
        .task { version = await readVersion() }
    }

    private func readVersion() async -> String? {
        await (try? Toolchain.locate())?.version()
    }

    private func update() async {
        isUpdating = true
        defer { isUpdating = false }
        let before = version
        do throws(VideoError) {
            try await Toolchain.locate().update()
            version = await readVersion()
            outcome = version == before ? "Zaten güncel." : "Güncellendi."
        } catch {
            outcome = "Güncellenemedi. \(error.suggestion ?? error.message)"
        }
    }
}
