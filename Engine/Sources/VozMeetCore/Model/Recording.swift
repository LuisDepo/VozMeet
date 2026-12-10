import Foundation

public enum TranscriptionLanguage: String, Codable, Sendable, CaseIterable {
    case es, en
    public var displayName: String { self == .es ? "Español" : "Inglés" }
}

public struct Word: Codable, Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Float
    /// Etiqueta cruda del diarizador ("S1"…), o nil si ningún turno la cubre.
    public var speaker: String?
    /// Otros hablantes activos en el centro de la palabra (habla superpuesta).
    public var alsoActive: [String]
    /// La palabra salió de la segunda pasada sobre un hueco (§6).
    public var recovered: Bool
}

public struct Utterance: Codable, Sendable, Equatable {
    public var speaker: String?
    public var start: Double
    public var end: Double
    public var text: String
    /// Hablantes que se superponen durante buena parte de la intervención (§5.4).
    public var overlapWith: [String]
    /// Parakeet detecta el idioma por ventana y no se puede forzar: en tramos poco claros a veces
    /// escribe en otro idioma. Se marca (no se borra) para revisarlo.
    public var unclear: Bool = false
}

public struct SpeakerSegment: Codable, Sendable {
    public var start: Double
    public var end: Double
    /// Huella WeSpeaker del segmento (vacía si el diarizador no la expuso).
    public var embedding: [Float]
    /// Sin superposición con otros hablantes: apto para huella limpia (§4.1).
    public var clean: Bool
}

public struct SpeakerInfo: Codable, Sendable {
    public var id: String
    public var label: String
    public var speechSeconds: Double
    public var centroid: [Float]
    public var segments: [SpeakerSegment]
    /// Nombre confirmado o sugerido (identificación; se llena después).
    public var name: String?
}

public struct QualityReport: Codable, Sendable {
    public var declaredSeconds: Double
    public var decodedSeconds: Double
    public var badPackets: Int
    public var speechSeconds: Double
    public var uncoveredSpeechSeconds: Double
    public var recoveredRegions: Int
    public var recoveredWords: Int
    public var repeatRatio: Double
    public var warnings: [String]
}

public struct StageTimings: Codable, Sendable {
    public var decode = 0.0, vad = 0.0, diarize = 0.0, transcribe = 0.0, recover = 0.0, total = 0.0
    public init() {}
}

public struct RecordingResult: Codable, Sendable {
    public static let schemaVersion = 1
    public var schema = RecordingResult.schemaVersion
    public var id: UUID
    public var sourcePath: String
    public var title: String
    public var meetingDate: Date?
    public var language: TranscriptionLanguage
    public var durationSeconds: Double
    public var processedAt: Date
    public var engine: String
    public var words: [Word]
    public var utterances: [Utterance]
    public var speakers: [SpeakerInfo]
    public var quality: QualityReport
    public var timings: StageTimings
    /// Archivo exportado (se reescribe en su lugar al confirmar nombres, §6).
    public var outputPath: String? = nil
    public var outputFormat: ExportFormat? = nil
    /// Perfiles elegidos como asistentes antes de procesar (§4.3).
    public var attendees: [UUID]? = nil
    /// Voces cuyo nombre ya confirmó el usuario (sus huellas se guardaron en los perfiles).
    public var confirmedSpeakers: [String]? = nil
    /// Copias en otros formatos pedidas desde el Historial (rutas); se pueden reescribir sin crear " (2)".
    public var extraExports: [String]? = nil

    public func label(for speaker: String?) -> String {
        guard let speaker, let s = speakers.first(where: { $0.id == speaker }) else { return "Hablante ?" }
        return s.name ?? s.label
    }
}

extension Utterance {
    enum CodingKeys: String, CodingKey { case speaker, start, end, text, overlapWith, unclear }
    /// Lee también resultados guardados antes de existir `unclear`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        speaker = try c.decodeIfPresent(String.self, forKey: .speaker)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        text = try c.decode(String.self, forKey: .text)
        overlapWith = try c.decodeIfPresent([String].self, forKey: .overlapWith) ?? []
        unclear = try c.decodeIfPresent(Bool.self, forKey: .unclear) ?? false
    }
}
