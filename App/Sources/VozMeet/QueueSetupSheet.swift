import SwiftUI
import VozMeetCore

/// "Nueva cola": asistentes y personas por reunión, formato e idioma, antes de procesar.
struct QueueSetupSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            Text("Nueva cola").font(.title2.bold())
            Text("Indica quiénes asistieron o cuántas personas había. Así el motor separa mejor las voces y solo busca a esas personas.")
                .foregroundStyle(.secondary)
            List {
                ForEach(model.pendingSetup) { job in
                    JobSetupRow(job: job)
                }
            }
            .frame(minHeight: 220)
            HStack {
                Picker("Formato", selection: $model.format) {
                    Text("Markdown (.md)").tag(ExportFormat.md)
                    Text("Word (.docx)").tag(ExportFormat.docx)
                    Text("Texto (.txt)").tag(ExportFormat.txt)
                }.frame(width: 240)
                Picker("Idioma", selection: $model.language) {
                    ForEach(TranscriptionLanguage.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.frame(width: 180)
                Spacer()
            }
            .onChange(of: model.format) { _, f in model.pendingSetup.forEach { $0.format = f } }
            .onChange(of: model.language) { _, l in model.pendingSetup.forEach { $0.language = l } }
            HStack {
                if model.isRunning, let d = model.lastOutputDir {
                    Text("La cola ya está en marcha: se guardará en \(d.lastPathComponent).").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancelar") { model.pendingSetup = [] }.keyboardShortcut(.cancelAction)
                if model.isRunning && model.lastOutputDir != nil {
                    Button("Agregar a la cola") { model.confirmSetup(askFolder: false) }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Elegir carpeta y procesar…") { model.confirmSetup(askFolder: true) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 720)
    }
}

struct JobSetupRow: View {
    @Environment(AppModel.self) private var model
    @Bindable var job: Job
    @State private var picking = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading) {
                Text(job.title).font(.headline)
                Text(job.url.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button(job.attendees.isEmpty ? "Asistentes…" : "\(job.attendees.count) asistentes") { picking = true }
                .sheet(isPresented: $picking) {
                    VStack(alignment: .leading) {
                        Text("Asistentes de «\(job.title)»").font(.headline)
                        AttendeePicker(selection: $job.attendees)
                        HStack { Spacer(); Button("Listo") { picking = false }.keyboardShortcut(.defaultAction) }
                    }
                    .padding(14)
                    .frame(width: 380, height: 460)
                }
            Stepper(value: $job.people, in: 0...40) {
                Text(job.people == 0 ? "Personas: auto" : "Personas: \(job.people)").monospacedDigit()
            }
            .frame(width: 150)
            Button(role: .destructive) { model.pendingSetup.removeAll { $0.id == job.id } } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

/// Selección de asistentes entre los perfiles guardados (búsqueda sin tildes).
struct AttendeePicker: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: [UUID]
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading) {
            TextField("Buscar", text: $query).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            ScrollView { LazyVStack(alignment: .leading, spacing: 6) { ForEach(filtered) { p in
                let on = selection.contains(p.id)
                Button {
                    if on { selection.removeAll { $0 == p.id } } else { selection.append(p.id) }
                } label: {
                    HStack {
                        Image(systemName: on ? "checkmark.square.fill" : "square")
                            .foregroundStyle(on ? Color.accentColor : Color.secondary)
                        Text(p.name)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(p.name)
                .accessibilityValue(on ? "elegido" : "no elegido")
            } }.padding(.vertical, 4) }
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Text("\(selection.count) elegidos").foregroundStyle(.secondary)
                Spacer()
                Button("Ninguno") { selection = [] }
            }
        }
        .padding(10)
    }

    var filtered: [VoiceProfile] {
        let q = ProfileStore.fold(query)
        return q.isEmpty ? model.profiles : model.profiles.filter { ProfileStore.fold($0.name).contains(q) }
    }
}
