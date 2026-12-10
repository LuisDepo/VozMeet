import Foundation

public enum ExportFormat: String, Codable, Sendable, CaseIterable { case md, docx, txt }

public enum TextExport {
    public static func render(_ r: RecordingResult, format: ExportFormat) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "es_CO")
        df.dateFormat = "d 'de' MMMM 'de' yyyy, h:mm a"
        let date = r.meetingDate.map { df.string(from: $0) } ?? "—"
        let names = r.speakers.filter { s in r.utterances.contains { $0.speaker == s.id } }.map { r.label(for: $0.id) }
        var lines: [String] = []
        if format == .md {
            lines += ["# \(r.title)", "", "- **Fecha:** \(date)", "- **Duración:** \(Format.hms(r.durationSeconds))",
                      "- **Idioma:** \(r.language.displayName)", "- **Participantes:** \(names.joined(separator: ", "))"]
            for w in r.quality.warnings { lines.append("- **Aviso:** \(w)") }
            lines.append("")
        } else {
            lines += [r.title, "Fecha: \(date)", "Duración: \(Format.hms(r.durationSeconds))",
                      "Idioma: \(r.language.displayName)", "Participantes: \(names.joined(separator: ", "))"]
            for w in r.quality.warnings { lines.append("Aviso: \(w)") }
            lines.append("")
        }
        for u in r.utterances {
            var line = "[\(Format.hms(u.start))] \(r.label(for: u.speaker)): \(u.unclear ? "[poco claro] " : "")\(u.text)"
            if !u.overlapWith.isEmpty {
                line += " [varios hablando a la vez: \(u.overlapWith.map { r.label(for: $0) }.joined(separator: ", "))]"
            }
            lines.append(format == .md ? line + "  " : line)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Escribe sin sobrescribir archivos ajenos: "x.txt", "x (2).txt"…
    public static func write(_ r: RecordingResult, format: ExportFormat, to dir: URL, replacing previous: URL? = nil) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let stem = r.meetingDate.map { d -> String in
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return "\(r.title) (\(f.string(from: d)))"
        } ?? r.title
        var url = previous ?? dir.appendingPathComponent("\(stem).\(format.rawValue)")
        if previous == nil {
            var n = 2
            while fm.fileExists(atPath: url.path) {
                url = dir.appendingPathComponent("\(stem) (\(n)).\(format.rawValue)"); n += 1
            }
        }
        if format == .docx {
            try DocxExport.data(r).write(to: url, options: .atomic)
        } else {
            try render(r, format: format).write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }
}
