import ArgumentParser
import BenchCore
import Foundation

@main
struct VMBench: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vmbench",
        abstract: "Medición de motores para VozMeet 2.0 (Etapa 1).",
        subcommands: [Models.self]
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
