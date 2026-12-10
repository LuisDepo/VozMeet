import SwiftUI
import UniformTypeIdentifiers
import VozMeetCore

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            AppHeader()
            Divider()
            HStack(spacing: 0) {
                Sidebar(section: $model.section)
                Divider()
                Group {
                    switch model.section {
                    case .processing: ProcessingView()
                    case .newRecording: NewRecordingView(dropTargeted: dropTargeted)
                    case .history: HistoryView()
                    case .voices: VoicesView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers {
                    if let u = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                       let url = URL(dataRepresentation: u, relativeTo: nil) { urls.append(url) }
                }
                model.choose(urls)
            }
            return true
        }
        .sheet(isPresented: Binding(get: { !model.pendingSetup.isEmpty }, set: { if !$0 { model.pendingSetup = [] } })) {
            QueueSetupSheet()
        }
        .sheet(item: Binding(get: { model.identifying.map { IdentifyID(id: $0) } }, set: { model.identifying = $0?.id })) { item in
            IdentifyView(resultID: item.id)
        }
        .sheet(item: Binding(get: { model.viewing.map { IdentifyID(id: $0) } }, set: { model.viewing = $0?.id })) { item in
            TranscriptView(resultID: item.id)
        }
        .alert("Aviso", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Aceptar") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

struct IdentifyID: Identifiable { let id: UUID }

/// "Ver": la transcripción dentro de la app.
struct TranscriptView: View {
    @Environment(\.dismiss) private var dismiss
    let resultID: UUID
    @State private var result: RecordingResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(result?.title ?? "").font(.title2.bold())
            ScrollView {
                Text(result.map { TextExport.render($0, format: .txt) } ?? "Cargando…")
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                if let p = result?.outputPath, FileManager.default.fileExists(atPath: p) {
                    Button("Abrir archivo") { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
                    Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
                }
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 720, idealWidth: 820, minHeight: 420, idealHeight: 600)
        .task { result = try? ResultStore.load(resultID) }
    }
}
