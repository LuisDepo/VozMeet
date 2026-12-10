import Foundation
import NaturalLanguage
import AppKit

/// Garantiza que la transcripción solo contenga el idioma elegido.
///
/// Causa raíz: Parakeet TDT v3/Ultra no tiene condicionamiento de idioma (el parámetro `language`
/// de FluidAudio solo filtra el alfabeto). En voz poco inteligible (lejos del micrófono, baja,
/// superpuesta) o cortada al borde de una ventana, el decodificador elige los tokens más probables
/// de cualquiera de sus 25 idiomas: inglés, portugués, holandés, alemán… No inventa en silencio,
/// pero sí "adivina" sobre voz que no entiende.
///
/// Remedio en dos pasos (ver `Pipeline`): 1) volver a transcribir el tramo con contexto
/// centrado de 15 s (recupera la mayoría de frases reales cortadas en un borde); 2) si aún no es
/// del idioma elegido, se reemplaza por `[inaudible]`. Nunca se publica texto en otro idioma.
public enum LanguageGuard {
    public static let inaudible = "[inaudible]"

    /// Palabras funcionales de idiomas ajenos que no existen en español.
    static let foreignForSpanish: Set<String> = [
        // inglés
        "the", "you", "that", "this", "what", "with", "and", "is", "are", "it's", "it", "don't", "i'm", "i",
        "of", "to", "thank", "yeah", "gonna", "was", "were", "for", "my", "so", "can", "like", "but", "be",
        "he", "she", "they", "we", "have", "just", "really", "very", "much", "good", "there", "their",
        "not", "do", "does", "did", "will", "would", "about", "from", "your", "our", "his", "her", "them",
        "an", "at", "on", "in", "or", "if", "yes", "well", "think", "know", "going", "get",
        "getting", "got", "thing", "little", "some", "somebody", "something", "that's", "it's", "let's",
        "we're", "you're", "they're", "i'll", "can't", "isn't", "wasn't", "because", "which", "who",
        "perfect", "thanks", "sorry", "please", "right", "sure", "nice", "great", "fine", "cool", "exactly",
        "everyone", "everybody", "people", "maybe", "already", "anyway", "actually", "probably",
        // portugués
        "não", "eu", "ela", "também", "isso", "você", "vai", "tá", "então", "muito", "obrigado",         "uma", "ele", "não", "há", "já", "cheguei",
        // alemán / holandés / escandinavo / finés
        "und", "der", "die", "das", "ist", "nicht", "wir", "ich", "auch", "jetzt", "kommt",         "daar", "nog", "even", "aan", "het", "een", "niet", "ook", "oké",
        "det", "är", "att", "och", "med", "så", "väl", "jeg", "er", "myös", "sieltä",
    ]

    /// Palabras funcionales del español (para no marcar español con alguna palabra prestada).
    static let spanish: Set<String> = [
        "el", "la", "que", "de", "y", "en", "los", "las", "un", "una", "es", "no", "por", "para", "con",
        "se", "lo", "pero", "como", "más", "sí", "yo", "usted", "eso", "esto", "está", "este", "esta",
        "del", "al", "le", "nos", "ya", "muy", "bien", "hay", "fue", "son", "su", "sus", "mi", "porque",
        "cuando", "donde", "qué", "también", "entonces", "bueno", "claro", "vamos", "ahí", "aquí", "todo",
    ]
    static let spanishForEnglish: Set<String> = spanish.subtracting(["no", "me", "a"])
    static let englishFunction: Set<String> = [
        "the", "you", "that", "this", "is", "are", "and", "of", "to", "for", "with", "it", "i", "we", "they",
    ]

    static let fillers: Set<String> = ["um", "eh", "mm", "mmm", "ah", "aja", "ajá", "uh", "hm", "ok", "okay"]

    /// Corrector ortográfico del sistema en español (NSSpellChecker se usa en el hilo principal).
    static func isSpanishWord(_ w: String) -> Bool {
        func check() -> Bool {
            let r = NSSpellChecker.shared.checkSpelling(
                of: w, startingAt: 0, language: "es", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
            return r.location == NSNotFound
        }
        return Thread.isMainThread ? check() : DispatchQueue.main.sync(execute: check)
    }

    static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "'’")).inverted)
            .map { $0.replacingOccurrences(of: "’", with: "'") }
            .filter { !$0.isEmpty }
    }

    /// ¿El texto está en otro idioma distinto del esperado?
    public static func isForeign(_ text: String, expected: TranscriptionLanguage) -> Bool {
        let toks = tokens(text)
        guard !toks.isEmpty, text != inaudible else { return false }
        switch expected {
        case .es:
            let f = toks.filter { foreignForSpanish.contains($0) }.count
            // "no" existe en ambos idiomas: no cuenta como prueba de español.
            let n = toks.filter { spanish.contains($0) && $0 != "no" }.count
            if f > n { return true }
            // Tramos cortos sin palabras funcionales: diccionario español del sistema.
            // Se ignoran nombres propios (mayúscula), números y muletillas.
            if n == 0 && toks.count <= 3 {
                let raw = text.components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
                let lower = raw.filter { $0.first?.isLowercase == true && !fillers.contains($0.lowercased()) }
                if !lower.isEmpty {
                    let unknown = lower.filter { !isSpanishWord($0) }.count
                    if unknown * 2 >= lower.count { return true }
                }
            }
            // Sin palabras funcionales claras: preguntar al reconocedor de idioma del sistema,
            // solo si el texto es suficientemente largo y la evidencia es fuerte.
            if f == 0 && n == 0 && toks.count >= 3 {
                let r = NLLanguageRecognizer()
                r.processString(text)
                let h = r.languageHypotheses(withMaximum: 5)
                let es = (h[.spanish] ?? 0) + (h[.catalan] ?? 0) + (h[.portuguese] ?? 0) * 0.5
                if let top = h.max(by: { $0.value < $1.value }), top.key != .spanish, top.key != .catalan,
                   top.key != .portuguese, top.value >= 0.8, es < 0.1 { return true }
            }
            return false
        case .en:
            let f = toks.filter { spanishForEnglish.contains($0) }.count
            let n = toks.filter { englishFunction.contains($0) }.count
            return f > n
        }
    }

    /// Divide las palabras en tramos separados por pausas, para revisar el idioma tramo a tramo.
    static func runs(_ words: [Word], pause: Double = 0.5) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var a = 0
        for i in words.indices where i > 0 {
            let prev = words[i - 1].text
            let sentenceEnd = prev.last.map { ".?!,;:".contains($0) } ?? false
            if words[i].start - words[i - 1].end >= pause || sentenceEnd { out.append(a..<i); a = i }
        }
        if !words.isEmpty { out.append(a..<words.count) }
        return out
    }

    /// Tramos (índices sobre `words`, ordenadas por tiempo) cuyo texto está en otro idioma.
    public static func foreignRuns(_ words: [Word], expected: TranscriptionLanguage) -> [Range<Int>] {
        let rs = runs(words)
        var flag = rs.map { r in isForeign(words[r].map(\.text).joined(separator: " "), expected: expected) }
        // Contagio: un fragmento corto (≤ 2 palabras, sin palabras funcionales del idioma) pegado
        // (< 1,5 s) a un tramo ajeno es la cola de la misma frase ("… little | room.").
        let native = expected == .es ? spanish : englishFunction
        var changed = true
        while changed {
            changed = false
            for (i, r) in rs.enumerated() where !flag[i] && r.count <= 2 {
                let toks = tokens(words[r].map(\.text).joined(separator: " "))
                if toks.contains(where: { native.contains($0) || fillers.contains($0) }) { continue }
                let prevF = i > 0 && flag[i - 1] && words[r.lowerBound].start - words[rs[i - 1].upperBound - 1].end < 1.5
                let nextF = i + 1 < rs.count && flag[i + 1] && words[rs[i + 1].lowerBound].start - words[r.upperBound - 1].end < 1.5
                if prevF || nextF { flag[i] = true; changed = true }
            }
        }
        // Une tramos ajenos contiguos en uno solo.
        var out: [Range<Int>] = []
        for (i, r) in rs.enumerated() where flag[i] {
            if let last = out.last, last.upperBound == r.lowerBound { out[out.count - 1] = last.lowerBound..<r.upperBound }
            else { out.append(r) }
        }
        return out
    }
}
