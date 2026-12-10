import Foundation

/// Métricas de la Etapa 1: WER, cpWER (WER con hablantes, mejor correspondencia de nombres) y DER aproximado.
public enum Scoring {
    // MARK: Normalización

    public static func normalize(_ text: String) -> [String] {
        let lowered = text.lowercased()
            .folding(options: [.diacriticInsensitive], locale: Locale(identifier: "es"))
        let cleaned = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(cleaned).split(separator: " ").map(String.init)
    }

    /// Distancia de edición en palabras (sustituciones + inserciones + borrados).
    public static func editDistance(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count {
                cur[j] = a[i - 1] == b[j - 1] ? prev[j - 1] : 1 + min(prev[j - 1], prev[j], cur[j - 1])
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    // MARK: Referencia

    public struct RefLine: Sendable {
        public let time: Double
        public let speaker: String
        public let text: String
    }

    /// Lee `[hh:mm:ss] Nombre: texto` (acepta `[*]`); ignora líneas `#`.
    public static func parseReference(_ text: String) -> [RefLine] {
        let re = try! NSRegularExpression(pattern: #"^\[(\d{1,2}):(\d{2}):(\d{2})\]\s*(?:\[\*\]\s*)?([^:]+):\s*(.*)$"#)
        var out: [RefLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let ns = line as NSString
            guard let m = re.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            func g(_ i: Int) -> String { ns.substring(with: m.range(at: i)) }
            let t = Double(Int(g(1))! * 3600 + Int(g(2))! * 60 + Int(g(3))!)
            let name = g(4).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "[]*")))
            out.append(RefLine(time: t, speaker: name, text: g(5)))
        }
        return out
    }

    /// Corrección parcial: solo cuentan las líneas con nombre real (no "Hablante N"/"Hablante ?").
    /// Devuelve esas líneas y los intervalos de tiempo que cubren (de su inicio al de la línea siguiente).
    public static func verifiedPortion(_ ref: [RefLine], total: Double) -> (lines: [RefLine], spans: [(Double, Double)]) {
        var lines: [RefLine] = []
        var spans: [(Double, Double)] = []
        for (i, l) in ref.enumerated() where !l.speaker.lowercased().hasPrefix("hablante") {
            let end = i + 1 < ref.count ? max(ref[i + 1].time, l.time + 1) : total
            lines.append(l)
            if let last = spans.last, abs(last.1 - l.time) < 0.01 { spans[spans.count - 1].1 = end } else { spans.append((l.time, end)) }
        }
        return (lines, spans)
    }

    /// Recorta la hipótesis a los intervalos verificados (por el centro de cada palabra).
    public static func restrict(_ h: Compare.Hypothesis, to spans: [(Double, Double)]) -> Compare.Hypothesis {
        func inside(_ t: Double) -> Bool { spans.contains { t >= $0.0 && t < $0.1 } }
        return Compare.Hypothesis(
            system: h.system, asr: h.asr, diarizer: h.diarizer, asrSeconds: h.asrSeconds,
            diarizerSeconds: h.diarizerSeconds, audioSeconds: h.audioSeconds,
            words: h.words.filter { inside(($0.start + $0.end) / 2) },
            turns: h.turns.filter { t in spans.contains { t.end > $0.0 && t.start < $0.1 } })
    }

    // MARK: Asignación óptima (Hungarian, minimiza costo)

    public static func hungarian(_ cost: [[Int]]) -> [Int] {
        let n = max(cost.count, cost.first?.count ?? 0)
        if n == 0 { return [] }
        var c = [[Int]](repeating: [Int](repeating: 0, count: n), count: n)
        for i in 0..<cost.count { for j in 0..<cost[i].count { c[i][j] = cost[i][j] } }
        let inf = Int.max / 4
        var u = [Int](repeating: 0, count: n + 1), v = [Int](repeating: 0, count: n + 1)
        var p = [Int](repeating: 0, count: n + 1), way = [Int](repeating: 0, count: n + 1)
        for i in 1...n {
            p[0] = i
            var j0 = 0
            var minv = [Int](repeating: inf, count: n + 1)
            var used = [Bool](repeating: false, count: n + 1)
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = inf, j1 = 0
                for j in 1...n where !used[j] {
                    let cur = c[i0 - 1][j - 1] - u[i0] - v[j]
                    if cur < minv[j] { minv[j] = cur; way[j] = j0 }
                    if minv[j] < delta { delta = minv[j]; j1 = j }
                }
                for j in 0...n {
                    if used[j] { u[p[j]] += delta; v[j] -= delta } else { minv[j] -= delta }
                }
                j0 = j1
            } while p[j0] != 0
            repeat { let j1 = way[j0]; p[j0] = p[j1]; j0 = j1 } while j0 != 0
        }
        var assignment = [Int](repeating: -1, count: n)
        for j in 1...n where p[j] > 0 { assignment[p[j] - 1] = j - 1 }
        return assignment
    }

    // MARK: Resultado

    public struct Score: Codable, Sendable {
        public let system: String
        public let refWords: Int
        public let wer: Double
        public let cpwer: Double
        public let wder: Double
        public let hypSpeakers: Int
        public let refSpeakers: Int
        public let rtfASR: Double
        public let rtfDiar: Double
        public let mapping: [String: String]
    }

    public static func score(_ h: Compare.Hypothesis, reference: [RefLine]) -> Score {
        let refAll = reference.flatMap { normalize($0.text) }
        let hypAll = h.words.flatMap { normalize($0.text) }
        let wer = Double(editDistance(refAll, hypAll)) / Double(max(refAll.count, 1))

        // cpWER: concatenar por hablante y emparejar hablantes con la asignación de menor error.
        let refSpk = Array(Set(reference.map(\.speaker))).sorted()
        let hypSpk = Array(Set(h.words.map(\.speaker))).sorted()
        let refText = Dictionary(uniqueKeysWithValues: refSpk.map { s in
            (s, reference.filter { $0.speaker == s }.flatMap { normalize($0.text) }) })
        let hypText = Dictionary(uniqueKeysWithValues: hypSpk.map { s in
            (s, h.words.filter { $0.speaker == s }.flatMap { normalize($0.text) }) })
        let n = max(refSpk.count, hypSpk.count)
        var cost = [[Int]](repeating: [Int](repeating: 0, count: n), count: n)
        for i in 0..<n {
            for j in 0..<n {
                let r = i < refSpk.count ? refText[refSpk[i]]! : []
                let hy = j < hypSpk.count ? hypText[hypSpk[j]]! : []
                cost[i][j] = editDistance(r, hy)
            }
        }
        let assign = hungarian(cost)
        var errors = 0
        var mapping: [String: String] = [:]
        for i in 0..<n {
            let j = assign[i]
            errors += cost[i][j]
            if i < refSpk.count, j >= 0, j < hypSpk.count { mapping[hypSpk[j]] = refSpk[i] }
        }
        let cpwer = Double(errors) / Double(max(refAll.count, 1))

        // WDER: de las palabras alineadas (iguales o sustituidas), fracción atribuida a otra persona.
        // No necesita tiempos exactos en la referencia (la humana solo tiene el inicio de cada línea).
        let refTagged = reference.flatMap { l in normalize(l.text).map { ($0, l.speaker) } }
        let hypTagged = h.words.flatMap { w in normalize(w.text).map { ($0, mapping[w.speaker] ?? "~\(w.speaker)") } }
        let wder = wordDiarizationError(ref: refTagged, hyp: hypTagged)

        return Score(
            system: h.system, refWords: refAll.count, wer: wer, cpwer: cpwer, wder: wder,
            hypSpeakers: Set(h.turns.map(\.speaker)).count, refSpeakers: refSpk.count,
            rtfASR: h.asrSeconds > 0 ? h.audioSeconds / h.asrSeconds : 0,
            rtfDiar: h.diarizerSeconds > 0 ? h.audioSeconds / h.diarizerSeconds : 0, mapping: mapping)
    }

    /// Alinea por distancia de edición y cuenta, entre pares alineados, los de hablante distinto.
    static func wordDiarizationError(ref: [(String, String)], hyp: [(String, String)]) -> Double {
        let n = ref.count, m = hyp.count
        if n == 0 || m == 0 { return n == 0 ? 0 : 1 }
        var d = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = Int32(i) }
        for j in 0...m { d[0][j] = Int32(j) }
        for i in 1...n {
            for j in 1...m {
                let sub = d[i - 1][j - 1] + (ref[i - 1].0 == hyp[j - 1].0 ? 0 : 1)
                d[i][j] = min(sub, d[i - 1][j] + 1, d[i][j - 1] + 1)
            }
        }
        var i = n, j = m, aligned = 0, wrong = 0
        while i > 0 && j > 0 {
            let sub = d[i - 1][j - 1] + (ref[i - 1].0 == hyp[j - 1].0 ? 0 : 1)
            if d[i][j] == sub {
                aligned += 1
                if ref[i - 1].1 != hyp[j - 1].1 { wrong += 1 }
                i -= 1; j -= 1
            } else if d[i][j] == d[i - 1][j] + 1 { i -= 1 } else { j -= 1 }
        }
        return Double(wrong) / Double(max(aligned, 1))
    }
}
