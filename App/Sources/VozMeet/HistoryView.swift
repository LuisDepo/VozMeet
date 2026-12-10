import SwiftUI
import VozMeetCore

struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: RecordingSummary.ID?
    @State private var toRemove: RecordingSummary?

    var body: some View {
        Table(model.history, selection: $selection) {
            TableColumn("Reunión") { s in Text(s.title).help(s.title) }.width(min: 220, ideal: 300)
            TableColumn("Fecha") { s in Text(s.meetingDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "—") }
                .width(110)
            TableColumn("Duración") { s in Text(Format.hms(s.durationSeconds)).monospacedDigit() }.width(80)
            TableColumn("Voces") { s in
                Text(s.voices == s.namedVoices ? "\(s.voices), todas con nombre" : "\(s.namedVoices) de \(s.voices) con nombre")
                    .foregroundStyle(s.voices == s.namedVoices ? Color.secondary : Color.orange)
            }.width(170)
            TableColumn("Procesada") { s in Text(s.processedAt.formatted(date: .abbreviated, time: .shortened)) }.width(150)
        }
        .contextMenu(forSelectionType: RecordingSummary.ID.self) { ids in
            if let id = ids.first, let s = model.history.first(where: { $0.id == id }) {
                Button("Identificar voces") { model.identifying = id }
                Button("Mostrar en Finder") { model.showInFinder(s.outputPath) }.disabled(s.outputPath == nil)
                Button("Reprocesar") { model.reprocess(s) }
                Divider()
                Button("Quitar del historial…") { toRemove = s }
            }
        } primaryAction: { ids in model.identifying = ids.first }
        .toolbar {
            ToolbarItemGroup {
                Button("Identificar voces") { model.identifying = selection }.disabled(selection == nil)
                Button("Reprocesar") {
                    if let s = model.history.first(where: { $0.id == selection }) { model.reprocess(s) }
                }.disabled(selection == nil)
                Button { model.refreshHistory() } label: { Label("Actualizar", systemImage: "arrow.clockwise") }
            }
        }
        .overlay {
            if model.history.isEmpty {
                ContentUnavailableView("Sin reuniones procesadas", systemImage: "clock")
            }
        }
        .confirmationDialog("¿Quitar «\(toRemove?.title ?? "")» del historial?",
                            isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } })) {
            Button("Mover a la Papelera", role: .destructive) { if let s = toRemove { model.removeFromHistory(s) }; toRemove = nil }
        } message: {
            Text("Se mueven a la Papelera los datos de identificación de esta reunión. La transcripción exportada y la grabación original no se tocan.")
        }
        .navigationTitle("Historial")
    }
}

struct VoicesView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<UUID>()
    @State private var query = ""
    @State private var confirmMerge = false

    var body: some View {
        VStack(alignment: .leading) {
            TextField("Buscar", text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 300)
            Table(filtered, selection: $selection) {
                TableColumn("Persona") { p in Text(p.name) }
                TableColumn("Huellas") { p in Text("\(p.fingerprints.count)").monospacedDigit() }.width(70)
                TableColumn("Voz registrada") { p in Text(Format.hms(p.fingerprints.reduce(0) { $0 + $1.seconds })).monospacedDigit() }.width(110)
                TableColumn("Origen") { p in Text(p.fingerprints.map(\.source).joined(separator: " · ")).lineLimit(1) }
            }
        }
        .padding(12)
        .toolbar {
            Button("Unir personas") { confirmMerge = true }.disabled(selection.count != 2)
        }
        .confirmationDialog("¿Unir estas dos personas en una sola?", isPresented: $confirmMerge) {
            let ps = model.profiles.filter { selection.contains($0.id) }
            if ps.count == 2 {
                Button("Conservar «\(ps[0].name)»") { merge(ps[1], into: ps[0]) }
                Button("Conservar «\(ps[1].name)»") { merge(ps[0], into: ps[1]) }
            }
        } message: { Text("Las huellas de ambas quedan en la persona que conserves. Se guarda copia de respaldo.") }
        .navigationTitle("Voces guardadas")
    }

    var filtered: [VoiceProfile] {
        let q = ProfileStore.fold(query)
        return q.isEmpty ? model.profiles : model.profiles.filter { ProfileStore.fold($0.name).contains(q) }
    }

    func merge(_ a: VoiceProfile, into b: VoiceProfile) {
        model.store?.merge(a.id, into: b.id)
        do { try model.store?.save() } catch { model.errorMessage = error.localizedDescription }
        model.refreshProfiles()
        selection = []
    }
}
