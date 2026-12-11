import AVFoundation
import SwiftUI
import VozMeetCore

/// Identificar voces de una reunión: escuchar, nombrar (perfil existente o nuevo), unir y guardar.
/// Al guardar, cada voz nombrada aporta su huella al perfil para reconocerla en el futuro.
struct IdentifyView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let resultID: UUID

    @State private var result: RecordingResult?
    @State private var names: [String: String] = [:]
    @State private var selected = Set<String>()
    @State private var audio: [Float]?
    @State private var player: AVAudioPlayer?
    @State private var playing: String?
    @State private var status: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let r = result {
                HStack {
                    VStack(alignment: .leading) {
                        Text(r.title).font(.title2.bold())
                        Text("Escucha cada voz y escribe su nombre. Si dos voces son la misma persona, márcalas y pulsa «Unir». Si en una voz hablan dos personas, pulsa «Dividir».")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                List {
                    ForEach(voices(r), id: \.id) { s in
                        VoiceRow(speaker: s, result: r, name: binding(s.id),
                                 selected: Binding(get: { selected.contains(s.id) },
                                                   set: { if $0 { selected.insert(s.id) } else { selected.remove(s.id) } }),
                                 isPlaying: playing == s.id, canPlay: audio != nil,
                                 play: { play(s) }, split: { splitVoice(s) })
                    }
                }
                HStack {
                    Button("Unir seleccionadas") { mergeSelected() }.disabled(selected.count < 2)
                    if let status { Text(status).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Guardar nombres") { save() }.keyboardShortcut(.defaultAction).disabled(saving)
                }
            } else {
                ProgressView("Cargando…")
            }
        }
        .padding(20)
        .frame(minWidth: 760, idealWidth: 820, minHeight: 380, idealHeight: 540, maxHeight: .infinity)
        .task { await load() }
        .onDisappear { player?.stop() }
    }

    func voices(_ r: RecordingResult) -> [SpeakerInfo] {
        r.speakers.filter { s in r.utterances.contains { $0.speaker == s.id } }
            .sorted { $0.speechSeconds > $1.speechSeconds }
    }

    func binding(_ id: String) -> Binding<String> {
        Binding(get: { names[id] ?? "" }, set: { names[id] = $0 })
    }

    func load() async {
        do {
            let r = try ResultStore.load(resultID)
            result = r
            for s in r.speakers { names[s.id] = s.name ?? "" }
            let url = URL(fileURLWithPath: r.sourcePath)
            if FileManager.default.fileExists(atPath: url.path) {
                status = "Preparando audio para escuchar…"
                let a = try await Task.detached { try await TolerantAudioDecoder.decode(url) }.value
                audio = a.samples
                status = nil
            } else {
                status = "No se encuentra la grabación original: no se puede escuchar."
            }
        } catch {
            status = error.localizedDescription
        }
    }

    /// Reproduce el fragmento limpio más largo de la voz (hasta 10 s).
    func play(_ s: SpeakerInfo) {
        if playing == s.id { player?.stop(); playing = nil; return }
        guard let audio else { return }
        let seg = s.segments.filter(\.clean).max { ($0.end - $0.start) < ($1.end - $1.start) }
            ?? s.segments.max { ($0.end - $0.start) < ($1.end - $1.start) }
        guard let seg else { return }
        let a = max(0, Int(seg.start * 16_000)), b = min(audio.count, Int(min(seg.end, seg.start + 10) * 16_000))
        guard a < b else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vozmeet-\(s.id).wav")
        do {
            try? FileManager.default.removeItem(at: url)
            try TolerantAudioDecoder.writeWAV(audio[a..<b], to: url)
            player?.stop()
            player = try AVAudioPlayer(contentsOf: url)
            player?.play()
            playing = s.id
            let len = Double(b - a) / 16_000
            DispatchQueue.main.asyncAfter(deadline: .now() + len) { if playing == s.id { playing = nil } }
        } catch { status = error.localizedDescription }
    }

    func splitVoice(_ s: SpeakerInfo) {
        guard var r = result else { return }
        player?.stop(); playing = nil
        guard let new = ResultEditing.split(&r, voice: s.id) else {
            status = "\(s.label) no tiene suficiente voz para separarla en dos."
            return
        }
        names[s.id] = ""; names[new] = ""
        result = r
        selected = []
        let label = r.speakers.first { $0.id == new }?.label ?? "la nueva voz"
        status = "\(s.label) se dividió en \(s.label) y \(label). Escucha cada una, nómbralas y pulsa «Guardar nombres»."
    }

    func mergeSelected() {
        guard var r = result else { return }
        let ids = voices(r).map(\.id).filter { selected.contains($0) }
        guard let keep = ids.first else { return }
        let keepName = ids.compactMap { names[$0] }.first { !$0.isEmpty } ?? ""
        for other in ids.dropFirst() { ResultEditing.merge(&r, voice: other, into: keep); names[other] = nil }
        names[keep] = keepName
        result = r
        selected = []
        status = "Voces unidas. Pulsa «Guardar nombres» para conservar el cambio."
    }

    func save() {
        guard var r = result, let store = model.store else { return }
        saving = true
        do {
            var chosen: [String: String?] = [:]
            for s in r.speakers { let n = names[s.id] ?? ""; chosen[s.id] = n.isEmpty ? nil : resolve(n) }
            let learned = try ResultEditing.confirm(&r, names: chosen, profiles: store)
            // Reescribir el mismo archivo (§6).
            var previous: URL? = nil
            if let p = r.outputPath, FileManager.default.fileExists(atPath: p) { previous = URL(fileURLWithPath: p) }
            let fmt = r.outputFormat ?? model.format
            let dir = previous?.deletingLastPathComponent() ?? model.lastOutputDir
                ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let out = try TextExport.write(r, format: fmt, to: dir, replacing: previous)
            r.outputPath = out.path
            r.outputFormat = fmt
            // Las copias TXT/MD/Word pedidas desde el Historial también llevan los nombres nuevos.
            for p in r.extraExports ?? [] where FileManager.default.fileExists(atPath: p) {
                let u = URL(fileURLWithPath: p)
                if let f = ExportFormat(rawValue: u.pathExtension) {
                    _ = try? TextExport.write(r, format: f, to: u.deletingLastPathComponent(), replacing: u)
                }
            }
            try ResultStore.save(r)
            model.refreshProfiles()
            model.refreshHistory()
            for j in model.jobs where j.resultID == r.id {
                j.unnamedVoices = voices(r).filter { $0.name == nil }.count
                j.outputURL = out
            }
            status = learned > 0 ? "Guardado. \(learned) voces aprendidas para próximas reuniones." : "Guardado."
            dismiss()
        } catch {
            status = error.localizedDescription
        }
        saving = false
    }

    /// Si el nombre coincide (sin tildes) con un perfil existente, se usa el nombre del perfil.
    func resolve(_ n: String) -> String {
        model.store?.find(name: n)?.name ?? n.trimmingCharacters(in: .whitespaces)
    }
}

struct VoiceRow: View {
    @Environment(AppModel.self) private var model
    let speaker: SpeakerInfo
    let result: RecordingResult
    @Binding var name: String
    @Binding var selected: Bool
    let isPlaying: Bool
    let canPlay: Bool
    let play: () -> Void
    let split: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { selected.toggle() } label: {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless).help("Marcar para unir").accessibilityLabel("Marcar \(speaker.label) para unir")
            Button(action: play) { Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle.fill").font(.title2) }
                .buttonStyle(.borderless).disabled(!canPlay).help("Escuchar esta voz")
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(speaker.label).font(.headline)
                    Text(Format.hms(speaker.speechSeconds) + " de voz").foregroundStyle(.secondary).monospacedDigit()
                    if (result.confirmedSpeakers ?? []).contains(speaker.id) {
                        Label("aprendida", systemImage: "checkmark.seal").font(.caption).foregroundStyle(.green)
                    }
                }
                ForEach(samples, id: \.self) { Text("«\($0)»").font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Button(action: split) { Image(systemName: "arrow.triangle.branch") }
                .buttonStyle(.borderless).help("Dividir: si en esta voz hablan dos personas, sepáralas")
                .accessibilityLabel("Dividir \(speaker.label)")
            NameField(text: $name).frame(width: 240)
        }
        .padding(.vertical, 4)
    }

    var samples: [String] {
        Array(result.utterances.filter { $0.speaker == speaker.id && $0.text.count > 25 && $0.text != LanguageGuard.inaudible }
            .sorted { $0.text.count > $1.text.count }.prefix(2).map(\.text))
    }
}

/// Campo de nombre con sugerencias de perfiles: búsqueda sin tildes, flechas + Enter eligen (§6).
struct NameField: View {
    @Environment(AppModel.self) private var model
    @Binding var text: String
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("Nombre", text: $text)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($focused)
                .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(matches.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                .onSubmit { if matches.indices.contains(highlighted) { text = matches[highlighted].name }; focused = false }
                .onChange(of: text) { _, _ in highlighted = 0 }
            if focused, !text.isEmpty, !(matches.count == 1 && matches[0].name == text) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(matches.prefix(5).enumerated()), id: \.element.id) { i, p in
                        Text(p.name)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(i == highlighted ? Color.accentColor.opacity(0.25) : .clear)
                            .contentShape(Rectangle())
                            .onTapGesture { text = p.name; focused = false }
                    }
                    if matches.isEmpty { Text("Persona nueva: se creará al guardar").font(.caption).foregroundStyle(.secondary).padding(4) }
                }
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    var matches: [VoiceProfile] {
        let q = ProfileStore.fold(text)
        guard !q.isEmpty else { return [] }
        return model.profiles.filter { ProfileStore.fold($0.name).contains(q) }
    }
}
