import SwiftUI
import VozMeetCore

/// Historial con el aspecto de la v1: una fila por reunión con Ver / TXT / MD / Word / Reprocesar / borrar.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var toRemove: RecordingSummary?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageTitle(title: "Historial") {
                    Button { model.showNotebook = true } label: { Label("Paquete NotebookLM…", systemImage: "books.vertical") }
                        .controlSize(.large).disabled(model.history.isEmpty)
                }
                let running = model.jobs.filter { !model.isFinished($0) }
                if !running.isEmpty {
                    card {
                        CardSectionHeader(text: "En proceso (\(running.count))", color: .blue)
                        ForEach(running) { j in
                            Divider()
                            HStack(spacing: 14) {
                                Text("🎙️").font(.system(size: 26))
                                Text(j.title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                Spacer()
                                Pill(text: j.isActive ? "Procesando" : "En cola", color: j.isActive ? .blue : .secondary)
                                Button("Ver avance") { model.section = .processing }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                        }
                    }
                }
                if model.history.isEmpty && running.isEmpty {
                    ContentUnavailableView("Sin reuniones procesadas", systemImage: "list.clipboard",
                                           description: Text("Las reuniones que proceses aparecerán aquí."))
                        .padding(.top, 60)
                } else if !model.history.isEmpty {
                    card {
                        CardSectionHeader(text: "Completadas (\(model.history.count))")
                        ForEach(model.history) { s in
                            Divider()
                            HistoryRow(s: s, onRemove: { toRemove = s })
                        }
                    }
                }
            }
            .padding(24)
        }
        .onAppear { model.refreshHistory() }
        .sheet(isPresented: Binding(get: { model.showNotebook }, set: { model.showNotebook = $0 })) { NotebookSheet() }
        .confirmationDialog("¿Quitar «\(toRemove?.title ?? "")» del historial?",
                            isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } })) {
            Button("Mover a la Papelera", role: .destructive) { if let s = toRemove { model.removeFromHistory(s) }; toRemove = nil }
        } message: {
            Text("Se mueven a la Papelera los datos de identificación de esta reunión. La transcripción exportada y la grabación original no se tocan.")
        }
    }

    func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.secondary.opacity(0.2)))
    }
}

struct HistoryRow: View {
    @Environment(AppModel.self) private var model
    let s: RecordingSummary
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text("🎙️").font(.system(size: 26))
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title).font(.system(size: 14, weight: .medium)).lineLimit(1).help(s.title)
                Text(meta).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
            if s.namedVoices < s.voices {
                Button { model.identifying = s.id } label: {
                    Text("Nombrar voces (\(s.voices - s.namedVoices))").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderless).foregroundStyle(.orange)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.orange.opacity(0.12), in: Capsule())
                .help("Hay voces sin nombre: nómbralas para que se reconozcan en próximas reuniones")
            } else {
                Pill(text: "Listo")
            }
            HStack(spacing: 6) {
                Button("Ver") { model.viewing = s.id }.buttonStyle(.borderedProminent)
                Button("TXT") { model.export(s, as: .txt) }
                Button("MD") { model.export(s, as: .md) }
                Button("Word") { model.export(s, as: .docx) }
                Button("Reprocesar") { model.reprocess(s) }
                Button(role: .destructive, action: onRemove) { Image(systemName: "trash") }
                    .buttonStyle(.borderedProminent).tint(.red).help("Quitar del historial")
            }
            .controlSize(.regular)
            .fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .contextMenu {
            Button("Identificar voces") { model.identifying = s.id }
            Button("Mostrar en Finder") { model.showInFinder(s.outputPath) }.disabled(s.outputPath == nil)
        }
    }

    var meta: String {
        let d = (s.meetingDate ?? s.processedAt).formatted(.dateTime.day().month(.defaultDigits).year().locale(Locale(identifier: "es_CO")))
        var parts = [d, Self.short(s.durationSeconds), s.voices == 1 ? "1 voz" : "\(s.voices) voces"]
        if let l = s.language { parts.append(l.displayName) }
        if let p = s.processingSeconds, p > 0 { parts.append("⏱ \(Self.short(p)) proc.") }
        return parts.joined(separator: " · ")
    }

    static func short(_ t: Double) -> String {
        let s = Int(t.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }
}

struct VoicesView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<UUID>()
    @State private var query = ""
    @State private var confirmMerge = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageTitle(title: "Perfiles de voz") {
                Button("Unir personas") { confirmMerge = true }.disabled(selection.count != 2)
                    .help("Selecciona dos personas (⌘-clic) que sean la misma")
            }
            Text("\(model.profiles.count) personas. Las huellas se aprenden al nombrar voces después de cada reunión.")
                .foregroundStyle(.secondary)
            TextField("Buscar", text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled().frame(maxWidth: 300)
            Table(filtered, selection: $selection) {
                TableColumn("Persona") { p in Text(p.name) }
                TableColumn("Huellas") { p in Text("\(p.fingerprints.count)").monospacedDigit() }.width(70)
                TableColumn("Voz registrada") { p in Text(Format.hms(p.fingerprints.reduce(0) { $0 + $1.seconds })).monospacedDigit() }.width(110)
                TableColumn("Origen") { p in Text(p.fingerprints.map(\.source).joined(separator: " · ")).lineLimit(1) }
            }
        }
        .padding(24)
        .confirmationDialog("¿Unir estas dos personas en una sola?", isPresented: $confirmMerge) {
            let ps = model.profiles.filter { selection.contains($0.id) }
            if ps.count == 2 {
                Button("Conservar «\(ps[0].name)»") { merge(ps[1], into: ps[0]) }
                Button("Conservar «\(ps[1].name)»") { merge(ps[0], into: ps[1]) }
            }
        } message: { Text("Las huellas de ambas quedan en la persona que conserves. Se guarda copia de respaldo.") }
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
