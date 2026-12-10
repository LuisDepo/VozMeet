import ArgumentParser
import BenchCore
import Foundation

@main
struct VMBench: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vmbench",
        abstract: "Medición de motores para VozMeet 2.0 (Etapa 1).",
        subcommands: [Models.self, PrepareCmd.self]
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
