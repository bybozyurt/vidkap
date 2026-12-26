import SwiftUI
import VidKapCore

struct MainView: View {
    static let windowID = "main"

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    #if DEBUG
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var isShowingSetup = false

    var body: some View {
        VStack(spacing: 0) {
            LinkBar()
            if let problem = model.problem { ProblemBanner(problem: problem) }
            Divider()
            if model.store.items.isEmpty {
                EmptyList()
            } else {
                if !model.preferences.isExtensionInstalled { setupBanner }
                list
            }
        }
        .frame(minWidth: 560, minHeight: 440)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Bitenleri temizle", systemImage: "checklist.checked") { model.store.removeFinished() }
                    .help("Biten indirmeleri listeden kaldırır, dosyalara dokunmaz")
                    .disabled(!model.store.items.contains(where: \.state.isFinished))
                SettingsLink { Label("Ayarlar", systemImage: "gearshape") }
                    .help("Ayarlar")
            }
        }
        .sheet(isPresented: $isShowingSetup) {
            VStack(spacing: 20) {
                ExtensionSetup()
                Button("Kapat") { isShowingSetup = false }.keyboardShortcut(.cancelAction)
            }
            .padding(28)
            .frame(width: 520)
        }
        .onAppear {
            model.openMainWindow = { openWindow(id: Self.windowID) }
            #if DEBUG
            DebugControl.openSettings = { openSettings() }
            #endif
        }
    }

    private var list: some View {
        List {
            ForEach(model.store.items) { DownloadRow(item: $0) }
        }
        .listStyle(.inset)
        .animation(.default, value: model.store.items.map(\.id))
    }

    private var setupBanner: some View {
        HStack {
            Label("Videoları doğrudan tarayıcıdan indirmek için Chrome eklentisini kur.", systemImage: "puzzlepiece.extension")
            Spacer()
            Button("Kur…") { isShowingSetup = true }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.5))
    }
}

/// Shown while something outside the app has to be fixed first.
private struct ProblemBanner: View {
    @Environment(AppModel.self) private var model
    let problem: VideoError

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(problem.message).bold()
                if let suggestion = problem.suggestion { Text(suggestion).textSelection(.enabled) }
            }
            Spacer()
            Button("Yeniden dene") { model.checkTools() }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }
}

private struct EmptyList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            Group {
                if model.preferences.isExtensionInstalled {
                    ContentUnavailableView {
                        Label("Henüz indirme yok", systemImage: "play.rectangle.on.rectangle")
                    } description: {
                        Text("Chrome’da bir videonun üzerine gelip İndir’e bas\nya da bağlantısını yukarıya yapıştır.")
                    }
                } else {
                    ExtensionSetup().frame(maxWidth: 460)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center)
    }
}

#if DEBUG
import ScreenCaptureKit
import VidKapBridge

/// Lets a test drive and photograph the debug build: write commands to `debug.txt` in the app's
/// folder, then send the process SIGUSR1. An app may capture its own windows without permission.
@MainActor
enum DebugControl {
    static var openSettings: () -> Void = {}
    private static var signalSource: DispatchSourceSignal?

    static func start(_ model: AppModel) {
        guard AppPaths.isOverridden else { return }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { Task { await run(model) } }
        source.resume()
        signalSource = source
    }

    private static func run(_ model: AppModel) async {
        let commands = (try? String(contentsOf: model.paths.base.appending(path: "debug.txt"), encoding: .utf8)) ?? ""
        for line in commands.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let argument = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "link": model.link.text = argument; model.link.start()
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            case "pause": model.store.items.first.map(model.store.pause)
            case "resume": model.store.items.first.map(model.store.resume)
            case "remove": model.store.items.first.map(model.store.remove)
            case "settings": openSettings()
            case "close": NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.forEach { $0.performClose(nil) }
            case "reveal": model.reveal(nil)
            case "menus":
                let titles = NSApp.mainMenu?.items.map { menu in
                    "\(menu.title): " + (menu.submenu?.items.map(\.title).filter { !$0.isEmpty }.joined(separator: " | ") ?? "")
                } ?? []
                try? Data(titles.joined(separator: "\n").utf8).write(to: model.paths.base.appending(path: argument))
            case "quit": NSApp.terminate(nil)
            case "state":
                let windows = NSApp.windows.filter(\.isVisible).map { "\($0.title) \($0.frame.size)" }
                let text = "active \(NSApp.isActive)\nwindows \(windows)\nbadge \(NSApp.dockTile.badgeLabel ?? "-")\n"
                try? Data(text.utf8).write(to: model.paths.base.appending(path: argument))
            case "wait": try? await Task.sleep(for: .seconds(Double(argument) ?? 1))
            case "shot": await capture(to: model.paths.base.appending(path: argument))
            default: break
            }
        }
    }

    private static func capture(to folder: URL) async {
        guard #available(macOS 14.4, *) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let windows = try await SCShareableContent.currentProcess.windows.filter {
                $0.owningApplication?.processID == getpid() && $0.isOnScreen && $0.frame.height > 60
            }
            for (index, window) in windows.enumerated() {
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let configuration = SCStreamConfiguration()
                configuration.width = Int(window.frame.width * 2)
                configuration.height = Int(window.frame.height * 2)
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                try png?.write(to: folder.appending(path: "\(index)-\(window.title ?? "").png"))
            }
        } catch {
            draw(to: folder)
        }
    }

    /// Nothing can be captured while the screen is locked. This lacks the glass effects, but shows the rest.
    private static func draw(to folder: URL) {
        for (index, window) in NSApp.windows.filter({ $0.isVisible && $0.frame.height > 60 }).enumerated() {
            guard let view = window.contentView?.superview,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?
                .write(to: folder.appending(path: "\(index)-\(window.title).png"))
        }
    }
}
#endif
