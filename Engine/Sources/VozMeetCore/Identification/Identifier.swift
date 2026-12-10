import Foundation

public struct IdentificationSettings: Codable, Sendable {
    /// Similitud mínima (coseno) para proponer un nombre.
    public var threshold: Float = 0.55
    /// Ventaja mínima frente al 2.º candidato (§4.4).
    public var margin: Float = 0.06
    /// Mínimo de voz limpia para confiar en la huella de un hablante.
    public var minCleanSeconds: Double = 4
    public init() {}

    /// Valores calibrados el 10-dic-2026 con 6 reuniones de la v1 (dejando una fuera cada vez):
    /// con lista de asistentes 21/24 correctos y 0 errados; sin lista 13/24 correctos y 1 errado.
    /// Recalibrar cuando haya más reuniones identificadas.
    public static func calibrated(withAttendees: Bool) -> IdentificationSettings {
        var s = IdentificationSettings()
        if withAttendees { s.threshold = 0.50; s.margin = 0.04 } else { s.threshold = 0.80; s.margin = 0.10 }
        return s
    }
}

public struct Suggestion: Codable, Sendable {
    public var speakerId: String
    public var profileId: UUID?
    public var name: String?
    public var score: Float
    public var runnerUp: String?
    public var runnerUpScore: Float
    public var reason: String
}

public enum Identifier {
    /// Huella de un hablante de una grabación: fragmentos limpios (sin superposición) ≥ 1 s, los más largos
    /// primero hasta ~120 s, promedio robusto sin atípicos (§4.1).
    public static func fingerprint(of s: SpeakerInfo, source: String) -> Fingerprint? {
        let segs = s.segments.filter { $0.clean && $0.end - $0.start >= 1.0 && !$0.embedding.isEmpty }
            .sorted { ($0.end - $0.start) > ($1.end - $1.start) }
        var picked: [SpeakerSegment] = []
        var secs = 0.0
        for seg in segs where secs < 120 { picked.append(seg); secs += seg.end - seg.start }
        guard !picked.isEmpty else {
            return s.centroid.isEmpty ? nil : Fingerprint(vector: Vec.normalized(s.centroid), seconds: s.speechSeconds,
                                                          fragments: 0, source: source, createdAt: Date())
        }
        let (v, kept) = Vec.robustMean(picked.map(\.embedding))
        return Fingerprint(vector: v, seconds: secs, fragments: kept, source: source, createdAt: Date())
    }

    /// Similitud de una huella con un perfil: la mejor de sus huellas.
    public static func score(_ v: [Float], _ p: VoiceProfile) -> Float {
        p.fingerprints.map { Vec.cosine(v, $0.vector) }.max() ?? -1
    }

    /// Propone nombres para los hablantes de una grabación.
    /// - `attendees`: si se da, solo se buscan esas personas (§4.3, la mejora más grande esperada).
    /// Asignación uno a uno dentro de la reunión: dos voces no reciben el mismo nombre.
    public static func suggest(
        for result: RecordingResult, profiles: [VoiceProfile], attendees: Set<UUID>? = nil,
        settings: IdentificationSettings = IdentificationSettings()
    ) -> [Suggestion] {
        let candidates = profiles.filter { attendees == nil || attendees!.contains($0.id) }
        var fps: [(SpeakerInfo, Fingerprint?)] = result.speakers.map { ($0, fingerprint(of: $0, source: result.title)) }
        fps = fps.filter { $0.0.speechSeconds > 0 }
        // Puntajes hablante × perfil
        let scores: [[Float]] = fps.map { (_, fp) in candidates.map { p in fp.map { score($0.vector, p) } ?? -1 } }
        // Orden de confianza: el par (hablante, perfil) más alto primero, sin repetir perfil ni hablante.
        var pairs: [(Int, Int, Float)] = []
        for i in scores.indices { for j in scores[i].indices { pairs.append((i, j, scores[i][j])) } }
        pairs.sort { $0.2 > $1.2 }
        var usedS = Set<Int>(), usedP = Set<Int>()
        var chosen: [Int: Int] = [:]
        for (i, j, sc) in pairs where !usedS.contains(i) && !usedP.contains(j) && sc >= settings.threshold {
            chosen[i] = j; usedS.insert(i); usedP.insert(j)
        }
        return fps.enumerated().map { i, item in
            let (spk, fp) = item
            let row = scores[i]
            let ranked = row.indices.sorted { row[$0] > row[$1] }
            let best = ranked.first, second = ranked.dropFirst().first
            let bestScore = best.map { row[$0] } ?? -1
            let secondScore = second.map { row[$0] } ?? -1
            func s(_ pid: UUID?, _ name: String?, _ reason: String) -> Suggestion {
                Suggestion(speakerId: spk.id, profileId: pid, name: name, score: bestScore,
                           runnerUp: second.map { candidates[$0].name }, runnerUpScore: secondScore, reason: reason)
            }
            guard fp != nil, (fp?.seconds ?? 0) >= settings.minCleanSeconds || fp?.fragments == 0 else {
                return s(nil, nil, "poca voz limpia")
            }
            guard let j = chosen[i] else {
                return s(nil, nil, bestScore < settings.threshold ? "sin coincidencia suficiente" : "nombre ya asignado a otra voz")
            }
            let rivals = row.indices.filter { $0 != j }.map { row[$0] }
            let rival = rivals.max() ?? -1
            if row[j] - rival < settings.margin { return s(nil, nil, "dudoso: muy parecido a otro perfil") }
            return s(candidates[j].id, candidates[j].name, "coincide")
        }
    }
}
