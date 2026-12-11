import AppKit
import Sparkle
import SwiftUI

@main
struct VozMeetApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Actualizaciones automáticas (Sparkle): revisa una vez al día el appcast de GitHub.
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var body: some Scene {
        WindowGroup("VozMeet") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1080, minHeight: 640)
                .onAppear { delegate.attach(model) }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Buscar actualizaciones…") { updater.checkForUpdates(nil) }
            }
            CommandGroup(replacing: .newItem) {
                Button("Agregar grabaciones…") { pickFiles(model) }.keyboardShortcut("o")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel?
    private var pending: [URL] = []

    /// Grabaciones abiertas desde Finder ("Abrir con", ícono del Dock) antes o después de cargar la ventana.
    @MainActor func attach(_ m: AppModel) {
        model = m
        if !pending.isEmpty { m.choose(pending); pending = [] }
        if let dir = ProcessInfo.processInfo.environment["VM_SNAPSHOT_DIR"] { snapshots(m, dir: dir) }
    }

    /// Solo para pruebas: dibuja cada sección a PNG (sirve aunque la pantalla esté bloqueada).
    @MainActor private func snapshots(_ m: AppModel, dir: String) {
        Task { @MainActor in
            for s in Section.allCases {
                m.section = s
                try? await Task.sleep(for: .seconds(1.5))
                guard let v = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                      let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(s.id).png"))
            }
            m.section = .history
            m.showNotebook = true
            try? await Task.sleep(for: .seconds(1.5))
            if let w = NSApp.windows.first(where: { $0.isVisible && $0.isSheet }), let v = w.contentView,
               let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/notebook.png"))
            }
            m.showNotebook = false
            try? await Task.sleep(for: .seconds(1))
            if let id = m.history.first?.id {
                m.viewing = id
                try? await Task.sleep(for: .seconds(1.5))
                if let w = NSApp.windows.first(where: { $0.isVisible && $0.isSheet }), let v = w.contentView,
                   let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/ver.png"))
                }
            }
            NSApp.terminate(nil)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            if let model { model.choose(urls) } else { pending += urls }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
func pickFiles(_ model: AppModel) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.allowedContentTypes = [.movie, .audio, .mpeg4Movie, .mpeg4Audio]
    panel.message = "Elige hasta \(AppModel.maxQueue) grabaciones de reuniones."
    panel.prompt = "Agregar"
    if panel.runModal() == .OK { model.choose(panel.urls) }
}
