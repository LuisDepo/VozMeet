import Foundation

/// Una huella de voz: promedio de varios fragmentos limpios de una persona en una grabación (§4.1).
public struct Fingerprint: Codable, Sendable {
    public var vector: [Float]
    public var seconds: Double
    public var fragments: Int
    public var source: String
    public var createdAt: Date
}

/// Perfil de una persona con VARIAS huellas (sala, virtual, distintas reuniones) en vez de un promedio único (§4.2).
public struct VoiceProfile: Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var fingerprints: [Fingerprint]
    public var createdAt: Date
}

public enum Vec {
    public static func normalized(_ v: [Float]) -> [Float] {
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return n > 0 ? v.map { $0 / n } : v
    }
    public static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return -1 }
        var d: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return na > 0 && nb > 0 ? d / (sqrt(na) * sqrt(nb)) : -1
    }
    public static func mean(_ vs: [[Float]]) -> [Float] {
        guard let first = vs.first else { return [] }
        var acc = [Float](repeating: 0, count: first.count)
        for v in vs where v.count == acc.count { for i in 0..<acc.count { acc[i] += v[i] } }
        return normalized(acc)
    }

    /// Promedio robusto: normaliza, descarta atípicos (coseno al promedio < media − 2σ o < 0,2) y vuelve a promediar.
    public static func robustMean(_ vs: [[Float]]) -> (vector: [Float], kept: Int) {
        let nv = vs.filter { !$0.isEmpty }.map(normalized)
        guard nv.count > 2 else { return (mean(nv), nv.count) }
        let m = mean(nv)
        let sims = nv.map { cosine($0, m) }
        let mu = sims.reduce(0, +) / Float(sims.count)
        let sd = sqrt(sims.map { ($0 - mu) * ($0 - mu) }.reduce(0, +) / Float(sims.count))
        let kept = zip(nv, sims).filter { $0.1 >= max(mu - 2 * sd, 0.2) }.map(\.0)
        return (mean(kept.isEmpty ? nv : kept), kept.count)
    }
}

/// Perfiles locales en cada Mac (§4.7): `~/Library/Application Support/VozMeet2/profiles.json`.
public final class ProfileStore: @unchecked Sendable {
    public let url: URL
    public private(set) var profiles: [VoiceProfile] = []

    public init(url: URL = VMPaths.appSupport.appendingPathComponent("profiles.json")) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            profiles = try dec.decode([VoiceProfile].self, from: Data(contentsOf: url))
        }
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Copia de respaldo antes de reescribir: nunca perder perfiles.
        if FileManager.default.fileExists(atPath: url.path) {
            let bak = url.deletingPathExtension().appendingPathExtension("bak.json")
            try? FileManager.default.removeItem(at: bak)
            try FileManager.default.copyItem(at: url, to: bak)
        }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .iso8601
        try enc.encode(profiles).write(to: url, options: .atomic)
    }

    /// Busca por nombre sin tildes ni mayúsculas (§6: buscador sin tildes).
    public func find(name: String) -> VoiceProfile? {
        let key = Self.fold(name)
        return profiles.first { Self.fold($0.name) == key }
    }

    public static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "es"))
            .split(separator: " ").joined(separator: " ")
    }

    /// Agrega una huella a la persona (la crea si no existe). Devuelve el id del perfil.
    @discardableResult
    public func add(_ fp: Fingerprint, to name: String) -> UUID {
        if let i = profiles.firstIndex(where: { Self.fold($0.name) == Self.fold(name) }) {
            profiles[i].fingerprints.append(fp)
            return profiles[i].id
        }
        let p = VoiceProfile(id: UUID(), name: name, fingerprints: [fp], createdAt: Date())
        profiles.append(p)
        return p.id
    }

    /// Une dos perfiles de la misma persona (UI "unir voces", §4.5).
    public func merge(_ a: UUID, into b: UUID) {
        guard let ia = profiles.firstIndex(where: { $0.id == a }), let ib = profiles.firstIndex(where: { $0.id == b }), ia != ib
        else { return }
        profiles[ib].fingerprints += profiles[ia].fingerprints
        profiles.remove(at: ia)
    }
}
