import Foundation

public struct TimedWord: Codable, Sendable {
    public let text: String
    public let start: Double
    public let end: Double
    public var speaker: String
    public var overlapped: Bool
}

public enum Draft {
    /// Une tokens SentencePiece ("▁" marca inicio de palabra) en palabras con tiempo.
    public static func words(from tokens: [(String, Double, Double)]) -> [TimedWord] {
        var out: [TimedWord] = []
        for (tok, s, e) in tokens {
            let startsWord = tok.hasPrefix("▁") || tok.hasPrefix(" ")
            let clean = tok.replacingOccurrences(of: "▁", with: "").trimmingCharacters(in: .whitespaces)
            if clean.isEmpty { continue }
            // La normalización de números puede emitir "20" sin "▁" tras una palabra ("en20"): separarlos.
            let digitAfterLetter = clean.first?.isNumber == true && out.last?.text.last?.isLetter == true
            if startsWord || out.isEmpty || digitAfterLetter {
                out.append(TimedWord(text: clean, start: s, end: e, speaker: "?", overlapped: false))
            } else {
                let last = out.removeLast()
                out.append(TimedWord(text: last.text + clean, start: last.start, end: e, speaker: "?", overlapped: false))
            }
        }
        return out
    }

    /// Asignación palabra por palabra (TRASPASO §5.2): el hablante con más solapamiento temporal con la palabra.
    public static func assign(_ words: inout [TimedWord], turns: [SpeakerTurn]) {
        for i in words.indices {
            let w = words[i]
            let mid = (w.start + w.end) / 2
            var bestSpk: String? = nil
            var bestOv = 0.0
            var activeAtMid = 0
            for t in turns where t.end > w.start - 0.5 && t.start < w.end + 0.5 {
                let ov = min(t.end, w.end) - max(t.start, w.start)
                if ov > bestOv { bestOv = ov; bestSpk = t.speaker }
                if t.start <= mid && t.end >= mid { activeAtMid += 1 }
            }
            if bestSpk == nil {
                // Palabra fuera de todo turno: el turno más cercano a menos de 1 s.
                let near = turns.min { abs(($0.start + $0.end) / 2 - mid) < abs(($1.start + $1.end) / 2 - mid) }
                if let near, min(abs(near.start - mid), abs(near.end - mid)) < 1.0 { bestSpk = near.speaker }
            }
            words[i].speaker = bestSpk ?? "?"
            words[i].overlapped = activeAtMid >= 2
        }
    }

    public static func hms(_ t: Double) -> String {
        let s = Int(t.rounded(.down))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    /// Texto de borrador: una línea por turno, `[hh:mm:ss] Hablante N: texto`; `[*]` si hubo superposición.
    public static func render(words: [TimedWord], labels: [String: String], header: String) -> String {
        var lines: [String] = [header]
        var cur: (spk: String, start: Double, text: [String], ov: Bool, lastEnd: Double)? = nil
        func flush() {
            guard let c = cur else { return }
            let name = labels[c.spk] ?? "Hablante ?"
            lines.append("[\(hms(c.start))]\(c.ov ? " [*]" : "") \(name): \(c.text.joined(separator: " "))")
        }
        for w in words {
            if let c = cur, c.spk == w.speaker, w.start - c.lastEnd < 1.5 {
                cur!.text.append(w.text)
                cur!.ov = c.ov || w.overlapped
                cur!.lastEnd = w.end
            } else {
                flush()
                cur = (w.speaker, w.start, [w.text], w.overlapped, w.end)
            }
        }
        flush()
        return lines.joined(separator: "\n") + "\n"
    }
}
