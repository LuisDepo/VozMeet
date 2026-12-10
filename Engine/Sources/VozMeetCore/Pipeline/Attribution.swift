import Foundation

public struct Turn: Codable, Sendable {
    public var speaker: String
    public var start: Double
    public var end: Double
    public init(speaker: String, start: Double, end: Double) { self.speaker = speaker; self.start = start; self.end = end }
}

/// Asignación palabra por palabra (TRASPASO §5.2) y armado de intervenciones.
public enum Attribution {
    public static func assign(_ words: inout [Word], turns: [Turn]) {
        // Barrido con índice: los turnos están ordenados por inicio.
        let sorted = turns.sorted { $0.start < $1.start }
        let maxLen = sorted.map { $0.end - $0.start }.max() ?? 0
        for i in words.indices {
            let w = words[i]
            let mid = (w.start + w.end) / 2
            var lo = 0, hi = sorted.count
            let from = w.start - maxLen - 1
            while lo < hi { let m = (lo + hi) / 2; if sorted[m].start < from { lo = m + 1 } else { hi = m } }
            var best: String? = nil, bestOv = 0.0
            var active: [String] = []
            var nearest: (String, Double)? = nil
            var k = lo
            while k < sorted.count, sorted[k].start <= w.end + 1.0 {
                let t = sorted[k]
                let ov = min(t.end, w.end) - max(t.start, w.start)
                if ov > bestOv { bestOv = ov; best = t.speaker }
                if t.start <= mid, t.end >= mid, !active.contains(t.speaker) { active.append(t.speaker) }
                let dist = mid < t.start ? t.start - mid : (mid > t.end ? mid - t.end : 0)
                if nearest == nil || dist < nearest!.1 { nearest = (t.speaker, dist) }
                k += 1
            }
            if best == nil, let n = nearest, n.1 < 1.0 { best = n.0 }
            words[i].speaker = best
            words[i].alsoActive = active.filter { $0 != best }
        }
    }

    /// Une palabras seguidas del mismo hablante (pausa < `maxPause`) en intervenciones.
    public static func utterances(_ words: [Word], maxPause: Double = 1.5, maxLength: Double = 60,
                                  language: TranscriptionLanguage = .es) -> [Utterance] {
        var out: [Utterance] = []
        var cur: (spk: String?, start: Double, end: Double, words: [Word])? = nil
        func flush() {
            guard let c = cur else { return }
            let dur = max(c.end - c.start, 0.01)
            // Superposición marcada si otro hablante estuvo activo en ≥ 40 % de las palabras.
            var counts: [String: Int] = [:]
            for w in c.words { for s in w.alsoActive { counts[s, default: 0] += 1 } }
            let overlap = counts.filter { Double($0.value) >= 0.4 * Double(c.words.count) && c.words.count >= 3 }
                .keys.sorted()
            _ = dur
            out.append(Utterance(
                speaker: c.spk, start: c.start, end: c.end,
                text: c.words.map(\.text).joined(separator: " "), overlapWith: overlap,
                unclear: Cleanup.looksWrongLanguage(c.words, expected: language)))
        }
        for w in words {
            if let c = cur, c.spk == w.speaker, w.start - c.end < maxPause, w.end - c.start < maxLength {
                cur!.end = w.end
                cur!.words.append(w)
            } else {
                flush()
                cur = (w.speaker, w.start, w.end, [w])
            }
        }
        flush()
        return out
    }
}
