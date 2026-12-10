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

    static let englishStop: Set<String> = ["the","you","that","this","what","with","and","is","are","it's","don't","i'm","of","to","thank","okay","yeah","gonna","was","for","my","so","can","like","but","be","he","she","they","we","have","just","really"]
    static let spanishStop: Set<String> = ["el","la","que","de","y","en","los","las","un","una","es","no","por","para","con","se","lo","pero","como","más","sí","yo","usted","eso","esto","está"]

    /// ¿La intervención parece de otro idioma (y la confianza es baja)?
    public static func looksWrongLanguage(_ words: [Word], expected: TranscriptionLanguage) -> Bool {
        let toks = words.map { $0.text.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        guard !toks.isEmpty else { return false }
        let foreign = expected == .es ? englishStop : spanishStop
        let native = expected == .es ? spanishStop : englishStop
        let f = toks.filter { foreign.contains($0) }.count, n = toks.filter { native.contains($0) }.count
        let conf = words.map(\.confidence).reduce(0, +) / Float(words.count)
        return f >= 1 && f > n && conf < 0.85
    }

    static func norm(_ s: String) -> String {
        s.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ")
    }

    /// Devuelve las intervenciones limpias y la proporción de repeticiones crudas.
    public static func clean(_ utts: [Utterance], vocab: [String: String] = defaultVocabulary,
                             language: TranscriptionLanguage = .es) -> ([Utterance], Double) {
        var repeats = 0
        for i in 1..<max(utts.count, 1) where i < utts.count {
            let a = norm(utts[i].text)
            if !a.isEmpty, a == norm(utts[i - 1].text) { repeats += 1 }
        }
        var out: [Utterance] = []
        for var u in utts {
            u.text = applyVocabulary(u.text.trimmingCharacters(in: .whitespaces), vocab)
            if LanguageGuard.isForeign(u.text, expected: language) { u.text = LanguageGuard.inaudible }
            while u.text.contains("\(LanguageGuard.inaudible) \(LanguageGuard.inaudible)") {
                u.text = u.text.replacingOccurrences(of: "\(LanguageGuard.inaudible) \(LanguageGuard.inaudible)", with: LanguageGuard.inaudible)
            }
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
