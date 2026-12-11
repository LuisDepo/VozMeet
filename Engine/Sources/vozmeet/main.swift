import ArgumentParser
import Foundation
import VozMeetCore

@main
struct VozMeetCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vozmeet", abstract: "Motor de VozMeet 2.0 (pruebas desde la terminal).",
        subcommands: [Process.self, MigrateV1.self, Identify.self, Notebook.self])
}

struct Process: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Transcribe y separa voces de una o varias grabaciones.")
    @Argument(help: "Grabaciones (solo se leen).") var files: [String]
    @Option(help: "Idioma: es o en.") var lang: String = "es"
    @Option(help: "Número exacto de hablantes, si se conoce.") var speakers: Int?
    @Option(help: "Mínimo de hablantes.") var minSpeakers: Int?
    @Option(help: "Máximo de hablantes.") var maxSpeakers: Int?
    @Option(help: "Carpeta donde guardar las transcripciones.") var out: String
    @Option(help: "Formato: md (por defecto), docx o txt.") var format: String = "md"
    @Option(parsing: .upToNextOption, help: "Asistentes (nombres de perfiles): limita la identificación y fija el número de voces.") var attendees: [String] = []

    func run() async throws {
        var opts = ProcessOptions()
        opts.language = TranscriptionLanguage(rawValue: lang) ?? .es
        opts.numSpeakers = speakers
        opts.minSpeakers = minSpeakers
        opts.maxSpeakers = maxSpeakers
        let fmt = ExportFormat(rawValue: format) ?? .md
        let store = try ProfileStore()
        var att: Set<UUID>? = nil
        if !attendees.isEmpty {
            att = Set(try attendees.map { n in
                guard let p = store.find(name: n) else { throw ValidationError("No hay perfil para \(n)") }
                return p.id })
            if opts.numSpeakers == nil { opts.minSpeakers = opts.minSpeakers ?? max(1, attendees.count - 2); opts.maxSpeakers = opts.maxSpeakers ?? attendees.count + 2 }
        }
        let pipeline = Pipeline()
        let t0 = Date()
        try await pipeline.loadModels()
        print(String(format: "Modelos cargados en %.1f s", Date().timeIntervalSince(t0)))
        for f in files {
            let url = URL(fileURLWithPath: (f as NSString).expandingTildeInPath)
            print("→ \(url.lastPathComponent)")
            do {
                var r = try await pipeline.process(url, options: opts)
                // Identificación automática (nombres propuestos; se confirman en la app).
                let sugg = Identifier.suggest(for: r, profiles: store.profiles, attendees: att,
                                              settings: .calibrated(withAttendees: att != nil))
                for sg in sugg { if let i = r.speakers.firstIndex(where: { $0.id == sg.speakerId }) { r.speakers[i].name = sg.name } }
                print("  voces: " + r.speakers.map { "\($0.label)=\($0.name ?? "—")" }.joined(separator: ", "))
                let saved = try ResultStore.save(r)
                let outURL = try TextExport.write(r, format: fmt, to: URL(fileURLWithPath: (out as NSString).expandingTildeInPath))
                let t = r.timings
                print(String(format: "  %@ de audio · %d hablantes · %d intervenciones · %d palabras (%d recuperadas en %d huecos)",
                             Format.hms(r.durationSeconds), r.speakers.count, r.utterances.count, r.words.count,
                             r.quality.recoveredWords, r.quality.recoveredRegions))
                print(String(format: "  tiempos: lectura %.1f · VAD %.1f · voces %.1f · texto %.1f · huecos %.1f · total %.1f s (%.0fx)",
                             t.decode, t.vad, t.diarize, t.transcribe, t.recover, t.total, r.durationSeconds / t.total))
                for w in r.quality.warnings { print("  aviso: \(w)") }
                print("  → \(outURL.path)\n  → \(saved.path)")
            } catch {
                print("  ✗ \(error)")
            }
        }
    }
}

struct MigrateV1: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "migrate-v1",
        abstract: "Recalcula las huellas de la v1 con WeSpeaker, calibra umbrales y crea los perfiles (la base v1 solo se lee).")
    @Option(help: "Base de datos de la v1.") var db: String = "~/VozMeet/data/vozmeet.db"
    @Option(help: "Carpeta de WAV procesados de la v1.") var processed: String = "~/VozMeet/data/processed"
    @Flag(help: "Solo calibrar, sin escribir perfiles.") var dryRun = false
    @Flag(help: "Usar los segmentos de la v1 en vez de rediarizar con Community-1.") var v1Segments = false
    @Flag(help: "Rediarizar indicando el número de personas confirmado en la v1.") var knownCount = false

    func run() async throws {
        let dbPath = (db as NSString).expandingTildeInPath
        let procDir = URL(fileURLWithPath: (processed as NSString).expandingTildeInPath)
        let entries: [V1Migration.Entry]
        if v1Segments {
            entries = try await V1Migration.fingerprints(dbPath: dbPath, processedDir: procDir) { print($0) }
        } else {
            // Preferir huellas de la diarización v2 (más limpias); completar con segmentos v1 a quien falte.
            let b = try await V1Migration.fingerprintsV2Diarization(dbPath: dbPath, processedDir: procDir, knownCount: knownCount) { print($0) }
            let covered = Set(b.map(\.person))
            let a = try await V1Migration.fingerprints(dbPath: dbPath, processedDir: procDir) { _ in }
            let extra = a.filter { !covered.contains($0.person) }
            print("Completadas con segmentos v1: \(Set(extra.map(\.person)).sorted().joined(separator: ", "))")
            entries = b + extra
        }
        let people = Set(entries.map(\.person))
        print("Huellas: \(entries.count) de \(people.count) personas")
        let maxScore: ([Float], [Fingerprint]) -> Float = { v, fps in fps.map { Vec.cosine(v, $0.vector) }.max() ?? -1 }
        let diag = V1Migration.diagnose(entries, score: maxScore)
        let wins = diag.filter { $0.1 > $0.2 }.count
        print("Diagnóstico (máx.): la persona correcta gana en \(wins) de \(diag.count)")
        for d in diag.sorted(by: { ($0.1 - $0.2) < ($1.1 - $1.2) }).prefix(12) {
            print(String(format: "  %@: correcta %.2f · impostor %.2f (%@)", d.0, d.1, d.2, d.3))
        }
        let g = diag.map(\.1).sorted(), im = diag.map(\.2).sorted()
        if !g.isEmpty { print(String(format: "  mediana correcta %.2f · mediana impostor %.2f", g[g.count/2], im[im.count/2])) }
        // Variante: centrar (restar la huella media de todas = componente de sala/canal) antes del coseno.
        let mu = Vec.mean(entries.map(\.fingerprint.vector))
        let center: ([Float]) -> [Float] = { v in Vec.normalized(zip(v, mu).map { $0 - $1 }) }
        let centered: ([Float], [Fingerprint]) -> Float = { v, fps in
            let cv = center(v); return fps.map { Vec.cosine(cv, center($0.vector)) }.max() ?? -1 }
        let diag2 = V1Migration.diagnose(entries, score: centered)
        let g2 = diag2.map(\.1).sorted(), im2 = diag2.map(\.2).sorted()
        print(String(format: "Diagnóstico (centrado): correcta gana en %d de %d · mediana correcta %.2f · impostor %.2f",
                     diag2.filter { $0.1 > $0.2 }.count, diag2.count, g2[g2.count/2], im2[im2.count/2]))
        let rows = V1Migration.calibrate(
            entries, thresholds: stride(from: Float(0.30), through: 0.80, by: 0.05).map { $0 },
            margins: [0, 0.02, 0.04, 0.06, 0.08, 0.10, 0.15])
        for att in [false, true] {
            print(att ? "\n== Con lista de asistentes ==" : "\n== Sin lista de asistentes ==")
            let best = rows.filter { $0.withAttendees == att }
                .sorted { ($0.correct - 3 * $0.wrong) > ($1.correct - 3 * $1.wrong) }.prefix(6)
            for r in best {
                print(String(format: "umbral %.2f margen %.2f → correctos %d, errados %d, sin nombre %d (conocidos %d, desconocidos %d)",
                             r.threshold, r.margin, r.correct, r.wrong, r.abstained, r.known, r.unknown))
            }
        }
        guard !dryRun else { return }
        let store = try ProfileStore()
        var added = 0
        for e in entries {
            if let p = store.find(name: e.person), p.fingerprints.contains(where: { $0.source == e.fingerprint.source }) { continue }
            store.add(e.fingerprint, to: e.person); added += 1
        }
        try store.save()
        print("\nPerfiles: \(store.profiles.count) (\(added) huellas nuevas) → \(store.url.path)")
    }
}

struct Identify: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Propone nombres para las voces de un resultado guardado.")
    @Argument(help: "Id del resultado (carpeta en Application Support/VozMeet2/Recordings).") var id: String
    @Option(parsing: .upToNextOption, help: "Asistentes (nombres de perfiles), si se conocen.") var attendees: [String] = []
    @Option(help: "Reescribir la transcripción en esta carpeta con los nombres.") var out: String?

    func run() async throws {
        guard let uuid = UUID(uuidString: id) else { throw ValidationError("Id inválido") }
        var r = try ResultStore.load(uuid)
        let store = try ProfileStore()
        var att: Set<UUID>? = nil
        if !attendees.isEmpty {
            att = Set(try attendees.map { n in
                guard let p = store.find(name: n) else { throw ValidationError("No hay perfil para \(n)") }
                return p.id
            })
        }
        let settings = IdentificationSettings.calibrated(withAttendees: att != nil)
        let sugg = Identifier.suggest(for: r, profiles: store.profiles, attendees: att, settings: settings)
        for s in sugg {
            let spk = r.speakers.first { $0.id == s.speakerId }!
            print(String(format: "%@ (%@ de voz): %@  [%.2f; 2.º %@ %.2f] %@", spk.label, Format.hms(spk.speechSeconds),
                         s.name ?? "—", s.score, s.runnerUp ?? "-", s.runnerUpScore, s.reason))
            if let i = r.speakers.firstIndex(where: { $0.id == s.speakerId }) { r.speakers[i].name = s.name }
        }
        try ResultStore.save(r)
        if let out { print(try TextExport.write(r, format: .md, to: URL(fileURLWithPath: (out as NSString).expandingTildeInPath)).path) }
    }
}

struct Notebook: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Arma el paquete para NotebookLM con las reuniones del historial.")
    @Option(help: "Carpeta donde guardar el paquete.") var out: String
    @Option(help: "Solo reuniones de este año.") var year: Int?
    @Option(help: "Máximo de palabras por archivo.") var maxWords: Int = NotebookExport.defaultMaxWords

    func run() throws {
        var rs = ResultStore.summaries().compactMap { try? ResultStore.load($0.id) }
        if let year { rs = rs.filter { $0.meetingDate.map { Calendar.current.component(.year, from: $0) } == year } }
        let s = try NotebookExport.write(rs, to: URL(fileURLWithPath: (out as NSString).expandingTildeInPath), maxWords: maxWords)
        print("\(s.meetings) reuniones · \(s.words) palabras · \(s.files.count) archivos")
        for f in s.files { print("  → \(f.path)") }
        if !s.withUnnamed.isEmpty { print("  aviso: con voces sin nombre: \(s.withUnnamed.joined(separator: ", "))") }
    }
}
