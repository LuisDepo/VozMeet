import Foundation

/// Paquete para NotebookLM (§7): varias reuniones por archivo Markdown, por año, bajo el límite
/// de palabras por fuente (NotebookLM: 500.000 palabras o 200 MB por fuente; se deja margen).
/// La fuente útil para "quién dijo qué" es la transcripción con nombres, no el audio.
public enum NotebookExport {
    public static let defaultMaxWords = 400_000

    public struct Part: Sendable {
        public var fileName: String
        public var text: String
        public var words: Int
        public var meetings: [String]
    }

    public struct Summary: Sendable {
        public var files: [URL]
        public var meetings: Int
        public var words: Int
        /// Reuniones que aún tienen voces sin nombre (salen como "Hablante N (reunión)").
        public var withUnnamed: [String]
    }

    static func words(_ s: String) -> Int { s.split(whereSeparator: { $0 == " " || $0 == "\n" }).count }

    static let dateLong: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "es_CO"); f.dateFormat = "EEEE d 'de' MMMM 'de' yyyy, h:mm a"; return f
    }()
    static let dateShort: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    /// Nombre de una voz en el paquete. Las voces sin nombre llevan la reunión para que NotebookLM
    /// no confunda "Hablante 3" de una reunión con "Hablante 3" de otra.
    static func speaker(_ r: RecordingResult, _ id: String?) -> String {
        guard let id, let s = r.speakers.first(where: { $0.id == id }) else { return "Persona no identificada" }
        if let n = s.name { return n }
        return "\(s.label) (sin identificar, \(r.title))"
    }

    /// Bloque de una reunión: cabecera y líneas `[hh:mm:ss] Nombre: texto`. Sin lista de asistentes
    /// (muchos asistentes no hablan); los que hablaron se ven en el texto.
    public static func meetingBlock(_ r: RecordingResult) -> [String] {
        let date = r.meetingDate.map { dateLong.string(from: $0) } ?? "fecha desconocida"
        var lines = ["", "---", "", "## Reunión: \(r.title) — \(r.meetingDate.map { dateShort.string(from: $0) } ?? "sin fecha")", "",
                     "- **Fecha:** \(date)", "- **Duración:** \(Format.hms(r.durationSeconds))", ""]
        for u in r.utterances {
            let t = u.text.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t == LanguageGuard.inaudible { continue }
            var line = "[\(Format.hms(u.start))] \(speaker(r, u.speaker)): \(t)"
            if !u.overlapWith.isEmpty {
                line += " (hablando a la vez con: \(u.overlapWith.map { speaker(r, $0) }.joined(separator: ", ")))"
            }
            lines.append(line + "  ")
        }
        return lines
    }

    static func header(year: String, part: Int, of total: Int, meetings: [RecordingResult]) -> [String] {
        let names = Set(meetings.flatMap { r in r.speakers.filter { s in r.utterances.contains { $0.speaker == s.id } }.compactMap(\.name) })
            .sorted { $0.localizedCompare($1) == .orderedAscending }
        var h = ["# Reuniones \(year)\(total > 1 ? " — parte \(part) de \(total)" : "")", "",
                 "Transcripciones de reuniones generadas por VozMeet (en el Mac, sin enviar audio a internet).",
                 "Cada línea es `[hh:mm:ss] Persona: lo que dijo`; la hora cuenta desde el inicio de esa reunión.",
                 "Las voces que no se pudieron identificar aparecen como «Hablante N (sin identificar, reunión)».",
                 "«(hablando a la vez con: …)» marca intervenciones con varias personas hablando al mismo tiempo.", "",
                 "**Reuniones en este archivo:**", ""]
        for r in meetings { h.append("- \(r.meetingDate.map { dateShort.string(from: $0) } ?? "sin fecha") · \(r.title) · \(Format.hms(r.durationSeconds))") }
        if !names.isEmpty { h += ["", "**Personas que hablan en estas reuniones:** \(names.joined(separator: ", ")).", ""] }
        return h
    }

    /// Arma los archivos: reuniones en orden de fecha, agrupadas por año y cortadas en partes
    /// de hasta `maxWords` (una reunión no se parte salvo que sola pase el límite).
    public static func build(_ results: [RecordingResult], maxWords: Int = defaultMaxWords, prefix: String = "Reuniones") -> [Part] {
        let sorted = results.sorted { ($0.meetingDate ?? $0.processedAt) < ($1.meetingDate ?? $1.processedAt) }
        let byYear = Dictionary(grouping: sorted) { r in
            r.meetingDate.map { String(Calendar.current.component(.year, from: $0)) } ?? "sin fecha"
        }
        var parts: [Part] = []
        for year in byYear.keys.sorted() {
            // Grupos de reuniones por tamaño.
            var groups: [[(RecordingResult, [String])]] = [[]]
            var count = 0
            let budget = maxWords - 2_000   // margen para la cabecera
            for r in byYear[year]! {
                var block = meetingBlock(r)
                var w = words(block.joined(separator: "\n"))
                while w > budget {   // reunión enorme: se parte por líneas
                    var cut = 0, acc = 0
                    while cut < block.count, acc + words(block[cut]) <= budget { acc += words(block[cut]); cut += 1 }
                    if !groups[groups.count - 1].isEmpty { groups.append([]) }
                    groups[groups.count - 1].append((r, Array(block[..<cut])))
                    groups.append([]); count = 0
                    block = ["", "## Reunión: \(r.title) (continuación)", ""] + block[cut...]
                    w = words(block.joined(separator: "\n"))
                }
                if count + w > budget, !groups[groups.count - 1].isEmpty { groups.append([]); count = 0 }
                groups[groups.count - 1].append((r, block)); count += w
            }
            groups.removeAll { $0.isEmpty }
            for (i, g) in groups.enumerated() {
                var meetings: [RecordingResult] = []
                for (r, _) in g where !meetings.contains(where: { $0.id == r.id }) { meetings.append(r) }
                let text = (header(year: year, part: i + 1, of: groups.count, meetings: meetings) + g.flatMap(\.1))
                    .joined(separator: "\n") + "\n"
                let name = groups.count > 1 ? "\(prefix) \(year) - parte \(i + 1).md" : "\(prefix) \(year).md"
                parts.append(Part(fileName: name, text: text, words: words(text), meetings: meetings.map(\.title)))
            }
        }
        return parts
    }

    /// Escribe el paquete en `dir`. Los archivos del paquete se reemplazan (son generados, del mismo nombre).
    public static func write(_ results: [RecordingResult], to dir: URL, maxWords: Int = defaultMaxWords) throws -> Summary {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let parts = build(results, maxWords: maxWords)
        var files: [URL] = []
        for p in parts {
            let u = dir.appendingPathComponent(p.fileName)
            try p.text.write(to: u, atomically: true, encoding: .utf8)
            files.append(u)
        }
        let unnamed = results.filter { r in r.speakers.contains { s in s.name == nil && r.utterances.contains { $0.speaker == s.id } } }.map(\.title)
        return Summary(files: files, meetings: results.count, words: parts.reduce(0) { $0 + $1.words }, withUnnamed: unnamed)
    }
}
