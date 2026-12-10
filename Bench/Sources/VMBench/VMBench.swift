import ArgumentParser
import BenchCore
import Foundation

@main
struct VMBench: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vmbench",
        abstract: "Medición de motores para VozMeet 2.0 (Etapa 1).",
        subcommands: [Models.self, PrepareCmd.self, CompareCmd.self, ScoreCmd.self, LangCheckCmd.self]
    )
}

struct Models: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Descarga (si faltan) y carga los modelos en ~/Library/Application Support/VozMeet2/Models.")

    @Argument(help: "Modelos a preparar (por defecto, todos): \(BenchModel.allCases.map(\.rawValue).joined(separator: ", "))")
    var names: [String] = []

    func run() async throws {
        let selected = try names.isEmpty
            ? BenchModel.allCases
            : names.map { name in
                guard let m = BenchModel(rawValue: name) else { throw ValidationError("Modelo desconocido: \(name)") }
                return m
            }
        var failures = 0
        for model in selected {
            let start = Date()
            print("→ \(model.label)…")
            do {
                let path = try await ModelFetcher.fetchAndLoad(model)
                print(String(format: "  ✓ listo en %.1f s  (%@)", Date().timeIntervalSince(start), path))
            } catch {
                failures += 1
                print("  ✗ falló: \(error)")
            }
        }
        if failures > 0 { throw ExitCode(1) }
    }
}

struct PrepareCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prepare",
        abstract: "Diariza, elige los 10 min con más superposición y genera el borrador a corregir.")

    @Option(help: "Carpeta de salida para borradores y tramos (iCloud, Medicion).")
    var out: String

    @Option(help: "Carpeta de trabajo (JSON intermedios).")
    var work: String = "work"

    @Option(help: "Duración del tramo en segundos.")
    var seconds: Double = 600

    @Argument(help: "Grabaciones (solo se leen).")
    var recordings: [String]

    func run() async throws {
        for path in recordings {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            print("→ \(url.lastPathComponent)")
            _ = try await Prepare.run(
                recording: url, outputDir: URL(fileURLWithPath: (out as NSString).expandingTildeInPath),
                workDir: URL(fileURLWithPath: work), windowSeconds: seconds) { print($0) }
        }
    }
}

struct CompareCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "compare", abstract: "Corre todos los motores sobre cada tramo y guarda las hipótesis.")
    @Option(help: "Carpeta de trabajo.") var work: String = "work"
    func run() async throws {
        let base = URL(fileURLWithPath: work)
        for dir in try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path })
        where FileManager.default.fileExists(atPath: dir.appendingPathComponent("tramo.wav").path) {
            print("→ \(dir.lastPathComponent)")
            _ = try await Compare.run(meetingWork: dir) { print($0) }
        }
    }
}

struct ScoreCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "score", abstract: "Puntúa las hipótesis contra referencia.txt y escribe resultados.md.")
    @Option(help: "Carpeta de trabajo.") var work: String = "work"
    @Option(help: "Carpeta Medicion (con <reunión>/referencia.txt).") var out: String
    @Option(help: "Nombre del archivo de referencia.") var reference: String = "referencia.txt"
    func run() async throws {
        let outURL = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
        let md = try Report.build(work: URL(fileURLWithPath: work), medicion: outURL, referenceName: reference)
        print(md)
        if reference == "referencia.txt" {
            try md.write(to: outURL.appendingPathComponent("resultados.md"), atomically: true, encoding: .utf8)
        }
    }
}

struct LangCheckCmd: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "langcheck", abstract: "Compara motores en los tramos marcados [poco claro].")
    @Option(help: "Archivo del informe.") var out: String
    @Argument(help: "IDs de resultados del motor.") var ids: [String]
    func run() async throws {
        try await LangCheck.run(resultIDs: ids, report: URL(fileURLWithPath: (out as NSString).expandingTildeInPath))
    }
}
