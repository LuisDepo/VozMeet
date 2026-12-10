import FluidAudio
import Foundation
import VozMeetCore

/// Etapa 1, pasos 3–4: diarizar la grabación completa, elegir los 10 min con más superposición
/// y generar el borrador (Parakeet Ultra + asignación palabra por palabra) para que Luijorge lo corrija.
public enum Prepare {
    public struct Report: Codable, Sendable {
        public let file: String
        public let declaredSeconds: Double
        public let decodedSeconds: Double
        public let badPackets: Int
        public let decodeSeconds: Double
        public let diarizeSeconds: Double
        public let speakersFull: Int
        public let overlapSecondsFull: Double
        public let window: WindowChoice
        public let asrSeconds: Double
        public let words: Int
        public let unassignedWords: Int
    }

    public static func shortName(for url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        let title = base.components(separatedBy: "-20").first?.trimmingCharacters(in: .whitespaces) ?? base
        if let r = base.range(of: #"-(\d{8})_"#, options: .regularExpression) {
            let d = base[r].dropFirst().prefix(8)
            return "\(title) (\(d.prefix(4))-\(d.dropFirst(4).prefix(2))-\(d.suffix(2)))"
        }
        return title
    }

    public static func run(
        recording: URL, outputDir: URL, workDir: URL, windowSeconds: Double = 600, log: (String) -> Void
    ) async throws -> Report {
        let name = shortName(for: recording)
        let fm = FileManager.default
        let out = outputDir.appendingPathComponent(name, isDirectory: true)
        let work = workDir.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        // 1. Audio (lectura tolerante; el original solo se lee).
        var t0 = Date()
        let audio = try await TolerantAudioDecoder.decode(recording)
        let decodeTime = Date().timeIntervalSince(t0)
        log(String(format: "  audio: %@ reales de %@ declarados, %d paquetes dañados (%.1f s)",
                   Draft.hms(audio.seconds), Draft.hms(audio.declaredSeconds), audio.badPackets, decodeTime))

        let total = max(audio.goodPackets + audio.badPackets, 1)
        guard Double(audio.badPackets) / Double(total) < 0.01 else {
            throw VMError.message("Demasiados paquetes dañados (\(audio.badPackets) de \(total)): archivo inservible o error del lector.")
        }

        // 2. Diarización completa (Community-1, VBx, conserva superposición).
        t0 = Date()
        let diarizer = OfflineDiarizerManager()
        diarizer.initialize(models: try await OfflineDiarizerModels.load(from: Paths.models))
        let result = try await diarizer.process(audio: audio.samples)
        let diarTime = Date().timeIntervalSince(t0)
        let turns = result.segments.map {
            SpeakerTurn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        }.sorted { $0.start < $1.start }
        let fullSpeakers = Set(turns.map(\.speaker)).count
        let fullOverlap = OverlapPicker.overlapSeconds(turns, total: audio.seconds)
        log(String(format: "  diarización: %d hablantes, %.0f s superpuestos, %.1f s (%.0fx tiempo real)",
                   fullSpeakers, fullOverlap, diarTime, audio.seconds / diarTime))
        try writeJSON(turns, to: work.appendingPathComponent("diarizacion_completa.json"))

        // 3. Ventana con más superposición.
        let win = OverlapPicker.bestWindow(turns: turns, totalSeconds: audio.seconds, length: windowSeconds)
        log(String(format: "  tramo elegido: %@–%@, %.0f s superpuestos, %d hablantes",
                   Draft.hms(win.start), Draft.hms(win.end), win.overlapSeconds, win.speakers))
        let a = Int(win.start * audio.sampleRate), b = min(audio.samples.count, Int(win.end * audio.sampleRate))
        let clip = audio.samples[a..<b]
        // Nunca sobrescribir lo que ya está en la carpeta de Luijorge (puede estar corrigiéndolo).
        try TolerantAudioDecoder.writeWAV(clip, to: freeURL(out.appendingPathComponent("tramo.wav")))
        try TolerantAudioDecoder.writeWAV(clip, to: work.appendingPathComponent("tramo.wav"))
        let clipTurns = turns.compactMap { t -> SpeakerTurn? in
            guard t.end > win.start, t.start < win.end else { return nil }
            return SpeakerTurn(speaker: t.speaker, start: max(t.start, win.start) - win.start,
                               end: min(t.end, win.end) - win.start)
        }
        try writeJSON(clipTurns, to: work.appendingPathComponent("diarizacion_tramo.json"))

        // 4. Borrador: Parakeet Ultra, español fijo (lección §6), palabras con tiempo.
        t0 = Date()
        let asrDir = Paths.models.appendingPathComponent(Repo.parakeetUltra.folderName, isDirectory: true)
        let asr = AsrManager()
        try await asr.loadModels(try await AsrModels.load(from: asrDir, version: .ultra))
        var state = TdtDecoderState.make()
        let asrResult = try await asr.transcribe(Array(clip), decoderState: &state, language: .spanish)
        let asrTime = Date().timeIntervalSince(t0)
        var words = Draft.words(from: (asrResult.tokenTimings ?? []).map { ($0.token, $0.startTime, $0.endTime) })
        Draft.assign(&words, turns: clipTurns)
        try writeJSON(words, to: work.appendingPathComponent("palabras_parakeet_ultra.json"))

        var labels: [String: String] = [:]
        for w in words where w.speaker != "?" && labels[w.speaker] == nil {
            labels[w.speaker] = "Hablante \(labels.count + 1)"
        }
        let header = """
        # BORRADOR PARA CORREGIR — \(name)
        # Tramo: \(Draft.hms(win.start)) a \(Draft.hms(win.end)) de la grabación original (\(recording.lastPathComponent)).
        # Los tiempos de cada línea cuentan desde el inicio de "tramo.wav" (está en esta misma carpeta).
        # Cómo corregir:
        #   1. Corrige el texto para que diga exactamente lo que se oye (sin resumir).
        #   2. Cambia "Hablante N" por el nombre real. Si una línea mezcla a dos personas, divídela en dos líneas.
        #   3. Si varios hablan a la vez, escribe una línea por persona con el mismo tiempo.
        #   4. [*] marca líneas donde la diarización detectó voces superpuestas: revísalas con más cuidado.
        #   5. Guarda el archivo como "referencia.txt" en esta carpeta (deja este borrador sin tocar).
        # Generado con Parakeet Ultra + Community-1 (FluidAudio 0.18.6).

        """
        let text = Draft.render(words: words, labels: labels, header: header)
        let draftURL = freeURL(out.appendingPathComponent("borrador.txt"))
        try text.write(to: draftURL, atomically: true, encoding: .utf8)
        if draftURL.lastPathComponent != "borrador.txt" { log("  (ya existía borrador.txt: el nuevo se guardó como \(draftURL.lastPathComponent))") }

        let report = Report(
            file: recording.lastPathComponent, declaredSeconds: audio.declaredSeconds, decodedSeconds: audio.seconds,
            badPackets: audio.badPackets, decodeSeconds: decodeTime, diarizeSeconds: diarTime,
            speakersFull: fullSpeakers, overlapSecondsFull: fullOverlap, window: win, asrSeconds: asrTime,
            words: words.count, unassignedWords: words.filter { $0.speaker == "?" }.count)
        try writeJSON(report, to: work.appendingPathComponent("informe.json"))
        log(String(format: "  borrador: %d palabras, %d sin hablante, ASR %.1f s", report.words, report.unassignedWords, asrTime))
        return report
    }

    /// "x.txt" si no existe; si existe, "x (2).txt", "x (3).txt"… (regla de la v1: nunca sobrescribir).
    public static func freeURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while true {
            let c = url.deletingLastPathComponent().appendingPathComponent("\(base) (\(n)).\(ext)")
            if !fm.fileExists(atPath: c.path) { return c }
            n += 1
        }
    }

    public static func writeJSON<T: Encodable>(_ value: T, to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(value).write(to: url)
    }
}
