import ArgumentParser
import Foundation
import VozMeetCore

@main
struct VozMeetCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vozmeet", abstract: "Motor de VozMeet 2.0 (pruebas desde la terminal).",
        subcommands: [Process.self])
}

struct Process: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Transcribe y separa voces de una o varias grabaciones.")
    @Argument(help: "Grabaciones (solo se leen).") var files: [String]
    @Option(help: "Idioma: es o en.") var lang: String = "es"
    @Option(help: "Número exacto de hablantes, si se conoce.") var speakers: Int?
    @Option(help: "Mínimo de hablantes.") var minSpeakers: Int?
    @Option(help: "Máximo de hablantes.") var maxSpeakers: Int?
    @Option(help: "Carpeta donde guardar las transcripciones.") var out: String
    @Option(help: "Formato: txt o md.") var format: String = "txt"

    func run() async throws {
        var opts = ProcessOptions()
        opts.language = TranscriptionLanguage(rawValue: lang) ?? .es
        opts.numSpeakers = speakers
        opts.minSpeakers = minSpeakers
        opts.maxSpeakers = maxSpeakers
        let fmt = ExportFormat(rawValue: format) ?? .txt
        let pipeline = Pipeline()
        let t0 = Date()
        try await pipeline.loadModels()
        print(String(format: "Modelos cargados en %.1f s", Date().timeIntervalSince(t0)))
        for f in files {
            let url = URL(fileURLWithPath: (f as NSString).expandingTildeInPath)
            print("→ \(url.lastPathComponent)")
            do {
                let r = try await pipeline.process(url, options: opts)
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
