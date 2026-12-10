import FluidAudio
import Foundation
import VozMeetCore

/// Investigación: ¿por qué Parakeet escribe frases en inglés en audio en español?
/// Para cada intervención marcada [poco claro] compara motores sobre el mismo audio,
/// con recorte corto y con una ventana de 15 s (como la usa el motor).
public enum LangCheck {
    public struct Case: Sendable {
        public let meeting: String
        public let index: Int
        public let start: Double
        public let end: Double
        public let text: String
        public let overlap: Bool
    }

    public static func cases(resultIDs: [String]) throws -> [(source: String, cases: [Case])] {
        var out: [(String, [Case])] = []
        for id in resultIDs {
            let r = try ResultStore.load(UUID(uuidString: id)!)
            var cs: [Case] = []
            var i = 0
            for u in r.utterances where u.unclear {
                i += 1
                cs.append(Case(meeting: r.title, index: i, start: u.start, end: u.end, text: u.text,
                               overlap: !u.overlapWith.isEmpty))
            }
            out.append((r.sourcePath, cs))
        }
        return out
    }

    static func rmsDB(_ x: ArraySlice<Float>) -> Double {
        guard !x.isEmpty else { return -120 }
        var s = 0.0
        for v in x { s += Double(v) * Double(v) }
        return 10 * log10(max(s / Double(x.count), 1e-12))
    }

    public static func run(resultIDs: [String], report: URL) async throws {
        let models = VMPaths.models
        func parakeet(_ v: AsrModelVersion) async throws -> AsrManager {
            let repo: Repo = v == .ultra ? .parakeetUltra : .parakeetV3
            let m = try await AsrModels.load(from: models.appendingPathComponent(repo.folderName),
                                             version: v, encoderPrecision: v == .v3 ? .int8V2 : .int8)
            let a = AsrManager(); try await a.loadModels(m); return a
        }
        let ultra = try await parakeet(.ultra)
        let v3 = try await parakeet(.v3)
        let nemES = UnifiedAsrManager(config: UnifiedConfig(family: .nemotronMultilingual(.es)))
        try await nemES.loadModels(to: models)
        let nemAuto = UnifiedAsrManager(config: UnifiedConfig(family: .nemotronMultilingual(.auto)))
        try await nemAuto.loadModels(to: models)

        func tdt(_ a: AsrManager, _ x: [Float]) async throws -> (String, Float) {
            var st = TdtDecoderState.make()
            let r = try await a.transcribe(x, decoderState: &st, language: .spanish)
            return (r.text, r.confidence)
        }

        var md = "# Investigación: frases en inglés en audio en español\n\n"
        md += "Cada caso se transcribe con cuatro motores sobre el mismo audio: recorte corto (1 s antes y después) y ventana de 15 s centrada (como trabaja el motor).\n\n"
        for (source, cs) in try cases(resultIDs: resultIDs) {
            let audio = try await TolerantAudioDecoder.decode(URL(fileURLWithPath: source))
            let x = audio.samples
            let sr = TolerantAudioDecoder.targetRate
            // Volumen de referencia: mediana de RMS por bloques de 1 s con voz (> -50 dB).
            var blocks: [Double] = []
            var p = 0
            while p + Int(sr) <= x.count { let d = rmsDB(x[p..<p + Int(sr)]); if d > -50 { blocks.append(d) }; p += Int(sr) }
            blocks.sort()
            let median = blocks.isEmpty ? -30 : blocks[blocks.count / 2]
            md += "## \(cs.first?.meeting ?? source)\n\nVolumen mediano de la voz en la reunión: \(String(format: "%.1f", median)) dB.\n\n"
            for c in cs {
                func clip(_ a: Double, _ b: Double) -> [Float] {
                    let i = max(0, Int(a * sr)), j = min(x.count, Int(b * sr))
                    return i < j ? Array(x[i..<j]) : []
                }
                let short = clip(c.start - 1, c.end + 1)
                let mid = (c.start + c.end) / 2
                let wide = clip(mid - 7.5, mid + 7.5)
                let level = rmsDB(x[max(0, Int(c.start * sr))..<min(x.count, max(Int(c.start * sr) + 1, Int(c.end * sr)))])
                md += "### \(c.index). \(Format.hms(c.start)) · \(String(format: "%.1f", c.end - c.start)) s · volumen \(String(format: "%+.1f", level - median)) dB vs. mediana\(c.overlap ? " · con superposición" : "")\n\n"
                md += "Texto original en la prueba: \(c.text)\n\n| Motor | Recorte corto | Ventana 15 s |\n|---|---|---|\n"
                let (us, uc) = try await tdt(ultra, short), (uw, wc) = try await tdt(ultra, wide)
                md += "| Parakeet Ultra | \(us) (conf. \(String(format: "%.2f", uc))) | \(uw) (conf. \(String(format: "%.2f", wc))) |\n"
                let (vs, vc) = try await tdt(v3, short), (vw, vwc) = try await tdt(v3, wide)
                md += "| Parakeet v3 | \(vs) (conf. \(String(format: "%.2f", vc))) | \(vw) (conf. \(String(format: "%.2f", vwc))) |\n"
                md += "| Nemotron Unified, español forzado | \(try await nemES.transcribe(short)) | \(try await nemES.transcribe(wide)) |\n"
                md += "| Nemotron Unified, idioma automático | \(try await nemAuto.transcribe(short)) | \(try await nemAuto.transcribe(wide)) |\n\n"
                print("caso \(c.index) listo")
            }
        }
        try md.write(to: report, atomically: true, encoding: .utf8)
    }
}
