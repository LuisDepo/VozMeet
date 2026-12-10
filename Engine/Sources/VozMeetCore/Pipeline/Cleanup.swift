import Foundation

/// Limpieza final (lecciones §6 de la v1): vocabulario, líneas de solo puntuación, repeticiones seguidas.
public enum Cleanup {
    /// Correcciones de ortografía (palabra completa, sin distinguir mayúsculas).
    public static let defaultVocabulary: [String: String] = [
        "conciliatura": "Consiliatura",
        "consiliatura": "Consiliatura",
    ]

    public static func applyVocabulary(_ text: String, _ vocab: [String: String] = defaultVocabulary) -> String {
        var t = text
        for (wrong, right) in vocab {
            t = t.replacingOccurrences(
                of: #"\b"# + NSRegularExpression.escapedPattern(for: wrong) + #"\b"#, with: right,
                options: [.regularExpression, .caseInsensitive])
        }
        return t
    }

    static func norm(_ s: String) -> String {
        s.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ")
    }

    /// Devuelve las intervenciones limpias y la proporción de repeticiones crudas.
    public static func clean(_ utts: [Utterance], vocab: [String: String] = defaultVocabulary) -> ([Utterance], Double) {
        var repeats = 0
        for i in 1..<max(utts.count, 1) where i < utts.count {
            let a = norm(utts[i].text)
            if !a.isEmpty, a == norm(utts[i - 1].text) { repeats += 1 }
        }
        var out: [Utterance] = []
        for var u in utts {
            u.text = applyVocabulary(u.text.trimmingCharacters(in: .whitespaces), vocab)
            let n = norm(u.text)
            if n.isEmpty { continue }  // solo puntuación
            if let last = out.last, last.speaker == u.speaker, norm(last.text) == n {
                out[out.count - 1].end = u.end  // misma línea otra vez: extender, no repetir
                continue
            }
            out.append(u)
        }
        return (out, utts.isEmpty ? 0 : Double(repeats) / Double(utts.count))
    }
}
