import AppKit
import SwiftUI

@main
struct VozMeetApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("VozMeet") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 640)
                .onAppear { delegate.attach(model) }
        }
        .commands {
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
