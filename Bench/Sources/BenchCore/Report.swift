import Foundation

public enum Report {
    public static func build(work: URL, medicion: URL, referenceName: String) throws -> String {
        let fm = FileManager.default
        var md = "# Medición Etapa 1 — resultados\n\n"
        md += "Menor es mejor en todo. WER = errores de palabras. cpWER = errores de palabras contando también a quién se atribuyen.\n"
        md += "WDER = de las palabras bien alineadas, % atribuidas a otra persona. (El DER clásico necesita tiempos exactos de inicio y fin de cada turno; la referencia humana solo tiene el inicio de cada línea.)\n\n"
        var all: [String: [Scoring.Score]] = [:]
        for dir in try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
            let refURL = medicion.appendingPathComponent(dir.lastPathComponent).appendingPathComponent(referenceName)
            let hypDir = dir.appendingPathComponent("hipotesis")
            guard fm.fileExists(atPath: refURL.path), fm.fileExists(atPath: hypDir.path) else {
                md += "## \(dir.lastPathComponent)\n\n_Sin \(referenceName) todavía._\n\n"
                continue
            }
            let fullRef = Scoring.parseReference(try String(contentsOf: refURL, encoding: .utf8))
            var scores: [Scoring.Score] = []
            var coverage = ""
            for f in try fm.contentsOfDirectory(at: hypDir, includingPropertiesForKeys: nil) where f.pathExtension == "json" {
                let h = try JSONDecoder().decode(Compare.Hypothesis.self, from: Data(contentsOf: f))
                let (ref, spans) = Scoring.verifiedPortion(fullRef, total: h.audioSeconds)
                let covered = spans.reduce(0) { $0 + $1.1 - $1.0 }
                coverage = String(format: "Parte corregida (líneas con nombre real): %d de %d líneas, %@ de %@ del tramo (%@).\n\n",
                                  ref.count, fullRef.count, Draft.hms(covered), Draft.hms(h.audioSeconds),
                                  spans.map { "\(Draft.hms($0.0))–\(Draft.hms($0.1))" }.joined(separator: ", "))
                guard !ref.isEmpty else { continue }
                scores.append(Scoring.score(Scoring.restrict(h, to: spans), reference: ref))
            }
            scores.sort { $0.cpwer < $1.cpwer }
            all[dir.lastPathComponent] = scores
            md += "## \(dir.lastPathComponent)\n\n" + coverage
            md += "Referencia: \(scores.first?.refWords ?? 0) palabras, \(scores.first?.refSpeakers ?? 0) hablantes.\n\n"
            md += "| Sistema | WER | cpWER | WDER | Voces detectadas | Velocidad ASR | Velocidad diarización |\n|---|---:|---:|---:|---:|---:|---:|\n"
            for s in scores {
                md += String(format: "| %@ | %.1f%% | %.1f%% | %.1f%% | %d | %.0fx | %@ |\n",
                             s.system, s.wer * 100, s.cpwer * 100, s.wder * 100, s.hypSpeakers, s.rtfASR,
                             s.rtfDiar > 0 ? String(format: "%.0fx", s.rtfDiar) : "(grabación completa)")
            }
            md += "\n"
        }
        return md
    }
}
