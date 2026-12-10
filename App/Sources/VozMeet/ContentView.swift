import SwiftUI
import UniformTypeIdentifiers
import VozMeetCore

enum Section: String, CaseIterable, Identifiable {
    case processing = "En proceso"
    case history = "Historial"
    case voices = "Voces guardadas"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .processing: return "waveform"
        case .history: return "clock"
        case .voices: return "person.2"
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var section: Section = .processing
    @State private var dropTargeted = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Section.allCases, selection: $section) { s in
                Label(s.rawValue, systemImage: s.icon).tag(s)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            Group {
                switch section {
                case .processing: ProcessingView()
                case .history: HistoryView()
                case .voices: VoicesView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { pickFiles(model) } label: { Label("Agregar grabaciones", systemImage: "plus") }
                }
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
                section = .processing
            }
            return true
        }
        .sheet(isPresented: Binding(get: { !model.pendingSetup.isEmpty }, set: { if !$0 { model.pendingSetup = [] } })) {
            QueueSetupSheet()
        }
        .sheet(item: Binding(get: { model.identifying.map { IdentifyID(id: $0) } }, set: { model.identifying = $0?.id })) { item in
            IdentifyView(resultID: item.id)
        }
        .alert("Aviso", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("Aceptar") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }
}

struct IdentifyID: Identifiable { let id: UUID }
