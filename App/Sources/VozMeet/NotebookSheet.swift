import AppKit
import SwiftUI
import VozMeetCore

/// Etapa 4: paquete para NotebookLM. Elige año y reuniones; se crean archivos .md con varias
/// reuniones cada uno, bajo el límite de palabras por fuente de NotebookLM.
struct NotebookSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var year = ""
    @State private var chosen = Set<UUID>()
    @State private var status: String?
    @State private var working = false

    var years: [String] {
        Array(Set(model.history.map(Self.year))).sorted(by: >)
    }
    static func year(_ s: RecordingSummary) -> String {
        s.meetingDate.map { String(Calendar.current.component(.year, from: $0)) } ?? "sin fecha"
    }
    var meetings: [RecordingSummary] {
        model.history.filter { Self.year($0) == year }
            .sorted { ($0.meetingDate ?? $0.processedAt) < ($1.meetingDate ?? $1.processedAt) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Paquete para NotebookLM").font(.title2.bold())
            Text("Se crean archivos Markdown con varias reuniones cada uno y los nombres de quién habla. Súbelos como fuentes a un cuaderno de NotebookLM para preguntar quién dijo qué. Cada archivo queda por debajo del límite de NotebookLM (500.000 palabras por fuente).")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker("Año", selection: $year) { ForEach(years, id: \.self) { Text($0).tag($0) } }
                    .frame(width: 180)
                Spacer()
                Button("Todas") { chosen.formUnion(meetings.map(\.id)) }
                Button("Ninguna") { chosen.subtract(meetings.map(\.id)) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(meetings) { s in
                        let on = chosen.contains(s.id)
                        Button {
                            if on { chosen.remove(s.id) } else { chosen.insert(s.id) }
                        } label: {
                            HStack {
                                Image(systemName: on ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(on ? Color.accentColor : Color.secondary)
                                Text(s.title).lineLimit(1)
                                Text(s.meetingDate?.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "es_CO"))) ?? "")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if s.namedVoices < s.voices {
                                    Text("\(s.voices - s.namedVoices) voces sin nombre").font(.caption).foregroundStyle(.orange)
                                }
                            }
                            .padding(.vertical, 6).padding(.horizontal, 8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            .frame(minHeight: 220)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            if meetings.contains(where: { chosen.contains($0.id) && $0.namedVoices < $0.voices }) {
                Text("Las voces sin nombre saldrán como «Hablante N (sin identificar, reunión)». Puedes nombrarlas antes en el Historial.")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let status { Text(status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text("\(chosen.count) reuniones elegidas").foregroundStyle(.secondary)
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Elegir carpeta y crear…") { create() }
                    .keyboardShortcut(.defaultAction).disabled(chosen.isEmpty || working)
            }
        }
        .padding(20)
        .frame(width: 640, height: 560)
        .onAppear {
            model.refreshHistory()
            year = years.first ?? ""
            chosen = Set(meetings.map(\.id))
        }
        .onChange(of: year) { _, _ in chosen = Set(meetings.map(\.id)) }
    }

    func create() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "¿Dónde guardar el paquete para NotebookLM?"
        panel.prompt = "Guardar aquí"
        if let p = UserDefaults.standard.string(forKey: "notebookDir") { panel.directoryURL = URL(fileURLWithPath: p) }
        else if let d = model.lastOutputDir { panel.directoryURL = d }
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        UserDefaults.standard.set(dir.path, forKey: "notebookDir")
        working = true
        let ids = meetings.map(\.id).filter { chosen.contains($0) }
        Task {
            do {
                let summary = try await Task.detached {
                    let rs = try ids.map { try ResultStore.load($0) }
                    return try NotebookExport.write(rs, to: dir)
                }.value
                status = "Listo: \(summary.meetings) reuniones en \(summary.files.count) archivo\(summary.files.count == 1 ? "" : "s") (\(summary.words.formatted()) palabras)."
                NSWorkspace.shared.activateFileViewerSelecting(summary.files)
            } catch {
                status = "No se pudo crear el paquete: \(error.localizedDescription)"
            }
            working = false
        }
    }
}
