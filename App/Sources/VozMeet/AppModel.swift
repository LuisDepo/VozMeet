import AppKit
import Foundation
import Observation
import VozMeetCore

/// Una grabación en la cola.
@Observable @MainActor
final class Job: Identifiable {
    enum Status: Equatable {
        case waiting
        case running(stage: String, fraction: Double)
        case done
        case failed(String)
    }

    let id = UUID()
    let url: URL
    var title: String
    var attendees: [UUID] = []
    /// Personas en la sala (0 = dejar que el motor lo decida).
    var people: Int = 0
    var language: TranscriptionLanguage = .es
    var format: ExportFormat = .md
    var outputDir: URL?
    var status: Status = .waiting
    var startedAt: Date?
    var finishedAt: Date?
    var resultID: UUID?
    var outputURL: URL?
    var warnings: [String] = []
    var unnamedVoices = 0
    /// Duración aproximada (la que declara el archivo; Teams a veces exagera).
    var declaredSeconds: Double = 0
    /// Si reemplaza el resultado de una grabación anterior (Reprocesar).
    var replacing: UUID?

    init(url: URL) {
        self.url = url
        title = MeetingName.parse(url).title
    }

    var isActive: Bool { if case .running = status { return true }; return false }
}

/// Grabación pendiente guardada en disco para retomar la cola si se cierra la app.
struct QueuedJob: Codable {
    var path: String
    var attendees: [UUID]
    var people: Int
    var language: TranscriptionLanguage
    var format: ExportFormat
    var outputDir: String?
    var replacing: UUID?
}

@Observable @MainActor
final class AppModel {
    static let maxQueue = 12

    var jobs: [Job] = []
    var history: [RecordingSummary] = []
    var profiles: [VoiceProfile] = []
    var modelsLoaded = false
    var lastOutputDir: URL? {
        didSet { UserDefaults.standard.set(lastOutputDir?.path, forKey: "lastOutputDir") }
    }
    var format: ExportFormat {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: "format") }
    }
    var language: TranscriptionLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: "language") }
    }
    /// Archivos elegidos que esperan la hoja "Nueva cola".
    var pendingSetup: [Job] = []
    /// Resultado abierto para identificar voces.
    var identifying: UUID?
    /// Transcripción abierta en "Ver".
    var viewing: UUID?
    var section: Section = .processing
    var showNotebook = false
    var errorMessage: String?

    private let pipeline = Pipeline()
    private var runner: Task<Void, Never>?
    let store: ProfileStore?

    init() {
        let d = UserDefaults.standard
        format = ExportFormat(rawValue: d.string(forKey: "format") ?? "") ?? .md
        language = TranscriptionLanguage(rawValue: d.string(forKey: "language") ?? "") ?? .es
        lastOutputDir = d.string(forKey: "lastOutputDir").map { URL(fileURLWithPath: $0) }
        store = try? ProfileStore()
        profiles = store?.profiles.sorted { $0.name.localizedCompare($1.name) == .orderedAscending } ?? []
        refreshHistory()
        restoreQueue()
    }

    // MARK: Cola persistente

    private static let queueURL = VMPaths.appSupport.appendingPathComponent("queue.json")
    /// Aviso en "En proceso" cuando se retomó una cola que quedó pendiente.
    var resumedNotice: String?

    /// Guarda las grabaciones que faltan (en cola o procesándose) para retomarlas al abrir.
    func saveQueue() {
        let pending = jobs.filter { !isFinished($0) }.map {
            QueuedJob(path: $0.url.path, attendees: $0.attendees, people: $0.people, language: $0.language,
                      format: $0.format, outputDir: $0.outputDir?.path, replacing: $0.replacing)
        }
        do {
            if pending.isEmpty {
                if FileManager.default.fileExists(atPath: Self.queueURL.path) { try FileManager.default.removeItem(at: Self.queueURL) }
            } else {
                try FileManager.default.createDirectory(at: VMPaths.appSupport, withIntermediateDirectories: true)
                try JSONEncoder().encode(pending).write(to: Self.queueURL, options: .atomic)
            }
        } catch { NSLog("VozMeet: no se pudo guardar la cola: \(error)") }
    }

    private func restoreQueue() {
        guard let data = try? Data(contentsOf: Self.queueURL),
              let saved = try? JSONDecoder().decode([QueuedJob].self, from: data), !saved.isEmpty else { return }
        var missing = 0
        for q in saved {
            let url = URL(fileURLWithPath: q.path)
            guard FileManager.default.fileExists(atPath: url.path) else { missing += 1; continue }
            let j = Job(url: url)
            j.attendees = q.attendees; j.people = q.people; j.language = q.language; j.format = q.format
            j.outputDir = q.outputDir.map { URL(fileURLWithPath: $0) }; j.replacing = q.replacing
            jobs.append(j)
        }
        var notice = jobs.isEmpty ? "" : "Se retomó la cola que quedó pendiente al cerrar la app (\(jobs.count) grabaciones)."
        if missing > 0 { notice += (notice.isEmpty ? "" : " ") + "\(missing) grabaciones ya no están en su carpeta y se omitieron." }
        resumedNotice = notice.isEmpty ? nil : notice
        saveQueue()
        startIfNeeded()
    }

    var isRunning: Bool { runner != nil }

    func refreshHistory() { history = ResultStore.summaries() }

    func refreshProfiles() {
        profiles = store?.profiles.sorted { $0.name.localizedCompare($1.name) == .orderedAscending } ?? []
    }

    // MARK: Cola

    /// Paso 1: el usuario elige archivos → hoja "Nueva cola" (asistentes, personas, formato).
    func choose(_ urls: [URL]) {
        let free = Self.maxQueue - jobs.filter { !isFinished($0) }.count - pendingSetup.count
        let picked = urls.filter { ["mp4", "m4a", "mov", "wav", "mp3", "aac", "caf"].contains($0.pathExtension.lowercased()) }
        if picked.count > free {
            errorMessage = "La cola admite hasta \(Self.maxQueue) grabaciones. Se agregaron las primeras \(max(free, 0))."
        }
        for u in picked.prefix(max(free, 0)) {
            let j = Job(url: u)
            j.format = format
            j.language = language
            pendingSetup.append(j)
        }
    }

    func isFinished(_ j: Job) -> Bool {
        switch j.status { case .done, .failed: return true; default: return false }
    }

    /// Paso 2: carpeta de salida. Si la cola ya corre, va a la última carpeta elegida (§6).
    func confirmSetup(askFolder: Bool) {
        var dir = lastOutputDir
        if askFolder || dir == nil {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.message = "¿Dónde quieres guardar las transcripciones? Todos los archivos de esta cola se guardarán en la carpeta que elijas."
            panel.prompt = "Guardar aquí"
            if let d = lastOutputDir { panel.directoryURL = d }
            guard panel.runModal() == .OK, let url = panel.url else { return }
            dir = url
            lastOutputDir = url
        }
        for j in pendingSetup {
            j.outputDir = dir
            format = j.format
            language = j.language
            jobs.append(j)
        }
        pendingSetup = []
        section = .processing
        saveQueue()
        startIfNeeded()
    }

    func remove(_ j: Job) {
        guard !j.isActive else { return }
        jobs.removeAll { $0.id == j.id }
        saveQueue()
    }

    func clearFinished() { jobs.removeAll { isFinished($0) } }

    func position(of j: Job) -> Int? {
        let waiting = jobs.filter { $0.status == .waiting }
        return waiting.firstIndex { $0.id == j.id }.map { $0 + 1 }
    }

    private func startIfNeeded() {
        guard runner == nil else { return }
        runner = Task { [weak self] in
            await self?.runQueue()
            self?.runner = nil
        }
    }

    private func runQueue() async {
        while let job = jobs.first(where: { $0.status == .waiting }) {
            await run(job)
        }
    }

    private func run(_ job: Job) async {
        job.startedAt = Date()
        job.status = .running(stage: VMPaths.modelsMissing
            ? "Descargando modelos (solo la primera vez en este Mac, unos 640 MB)…" : "Cargando modelos…", fraction: 0)
        do {
            if !modelsLoaded { try await pipeline.loadModels(); modelsLoaded = true }
            var opts = ProcessOptions()
            opts.language = job.language
            let n = job.people > 0 ? job.people : job.attendees.count
            if n >= 2 {
                // Con la sala conocida se evita que el motor junte varias personas en una voz.
                opts.minSpeakers = max(2, n * 2 / 3)
                opts.maxSpeakers = n + 2
            }
            let r0 = try await pipeline.process(job.url, options: opts) { stage, frac in
                Task { @MainActor in job.status = .running(stage: stage.rawValue, fraction: frac) }
            }
            var r = r0
            if let old = job.replacing { r.id = old }
            r.attendees = job.attendees.isEmpty ? nil : job.attendees
            if let store {
                let att = job.attendees.isEmpty ? nil : Set(job.attendees)
                let sugg = Identifier.suggest(for: r, profiles: store.profiles, attendees: att,
                                              settings: .calibrated(withAttendees: att != nil))
                for s in sugg { if let i = r.speakers.firstIndex(where: { $0.id == s.speakerId }) { r.speakers[i].name = s.name } }
            }
            var previous: URL? = nil
            if let old = job.replacing, let prev = try? ResultStore.load(old), let p = prev.outputPath,
               FileManager.default.fileExists(atPath: p), prev.outputFormat == job.format {
                previous = URL(fileURLWithPath: p)
            }
            let dir = job.outputDir ?? lastOutputDir ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let out = try TextExport.write(r, format: job.format, to: dir, replacing: previous)
            r.outputPath = out.path
            r.outputFormat = job.format
            try ResultStore.save(r)
            job.resultID = r.id
            job.outputURL = out
            job.warnings = r.quality.warnings
            job.unnamedVoices = r.speakers.filter { s in s.name == nil && r.utterances.contains { $0.speaker == s.id } }.count
            job.status = .done
        } catch {
            job.status = .failed(error.localizedDescription)
        }
        job.finishedAt = Date()
        saveQueue()
        refreshHistory()
    }

    // MARK: Historial

    func reprocess(_ s: RecordingSummary) {
        let url = URL(fileURLWithPath: s.sourcePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = "No se encuentra la grabación original: \(url.path)"
            return
        }
        let j = Job(url: url)
        j.replacing = s.id
        if let r = try? ResultStore.load(s.id) {
            j.attendees = r.attendees ?? []
            j.format = r.outputFormat ?? format
            j.language = r.language
            j.outputDir = r.outputPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        }
        jobs.append(j)
        section = .processing
        saveQueue()
        startIfNeeded()
    }

    /// TXT / MD / Word desde el Historial: escribe junto a la transcripción principal y la muestra en Finder.
    func export(_ s: RecordingSummary, as fmt: ExportFormat) {
        do {
            var r = try ResultStore.load(s.id)
            let main = r.outputPath.map { URL(fileURLWithPath: $0) }
            let dir = main?.deletingLastPathComponent() ?? lastOutputDir
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let fm = FileManager.default
            var previous: URL?
            if let main, main.pathExtension == fmt.rawValue, fm.fileExists(atPath: main.path) { previous = main }
            if previous == nil, let p = (r.extraExports ?? []).first(where: { $0.hasSuffix(".\(fmt.rawValue)") && fm.fileExists(atPath: $0) }) {
                previous = URL(fileURLWithPath: p)
            }
            let url = try TextExport.write(r, format: fmt, to: dir, replacing: previous)
            if url != main, !(r.extraExports ?? []).contains(url.path) {
                r.extraExports = (r.extraExports ?? []) + [url.path]
                _ = try ResultStore.save(r)
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { errorMessage = "No se pudo exportar: \(error.localizedDescription)" }
    }

    /// Mueve a la Papelera (recuperable) los datos guardados de una reunión; no toca exportes ni originales.
    func removeFromHistory(_ s: RecordingSummary) {
        do {
            try FileManager.default.trashItem(at: ResultStore.directory(for: s.id), resultingItemURL: nil)
        } catch { errorMessage = error.localizedDescription }
        refreshHistory()
    }

    func showInFinder(_ path: String?) {
        guard let path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
