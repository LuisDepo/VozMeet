import Foundation

/// Guarda cada resultado en disco (§6: los datos para identificar voces no deben vivir solo en memoria).
public enum ResultStore {
    public static func directory(for id: UUID) -> URL {
        VMPaths.recordings.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    @discardableResult
    public static func save(_ r: RecordingResult) throws -> URL {
        let dir = directory(for: r.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        let url = dir.appendingPathComponent("result.json")
        try enc.encode(r).write(to: url, options: .atomic)
        try enc.encode(RecordingSummary(r)).write(to: dir.appendingPathComponent("summary.json"), options: .atomic)
        return url
    }

    public static func load(_ id: UUID) throws -> RecordingResult {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(RecordingResult.self, from: Data(contentsOf: directory(for: id).appendingPathComponent("result.json")))
    }

    /// Resúmenes livianos para el historial (más reciente primero).
    public static func summaries() -> [RecordingSummary] {
        let fm = FileManager.default
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let dirs = try? fm.contentsOfDirectory(at: VMPaths.recordings, includingPropertiesForKeys: nil) else { return [] }
        var out: [RecordingSummary] = []
        for d in dirs {
            let sURL = d.appendingPathComponent("summary.json")
            if let data = try? Data(contentsOf: sURL), let s = try? dec.decode(RecordingSummary.self, from: data), s.language != nil {
                out.append(s)
            } else if let id = UUID(uuidString: d.lastPathComponent), let r = try? load(id) {
                // Resultados anteriores al resumen (o a sus campos nuevos): se crea una vez.
                let s = RecordingSummary(r)
                let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
                try? enc.encode(s).write(to: sURL, options: .atomic)
                out.append(s)
            }
        }
        return out.sorted { $0.processedAt > $1.processedAt }
    }
}

public struct RecordingSummary: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var title: String
    public var meetingDate: Date?
    public var durationSeconds: Double
    public var processedAt: Date
    public var sourcePath: String
    public var outputPath: String?
    public var voices: Int
    public var namedVoices: Int
    public var confirmed: Bool
    public var language: TranscriptionLanguage?
    public var processingSeconds: Double?
    public var outputFormat: ExportFormat?

    public init(_ r: RecordingResult) {
        id = r.id; title = r.title; meetingDate = r.meetingDate; durationSeconds = r.durationSeconds
        processedAt = r.processedAt; sourcePath = r.sourcePath; outputPath = r.outputPath
        let speaking = r.speakers.filter { s in r.utterances.contains { $0.speaker == s.id } }
        voices = speaking.count
        namedVoices = speaking.filter { $0.name != nil }.count
        confirmed = !(r.confirmedSpeakers ?? []).isEmpty
        language = r.language; processingSeconds = r.timings.total; outputFormat = r.outputFormat
    }
}
