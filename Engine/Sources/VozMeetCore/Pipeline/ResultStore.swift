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
        return url
    }

    public static func load(_ id: UUID) throws -> RecordingResult {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(RecordingResult.self, from: Data(contentsOf: directory(for: id).appendingPathComponent("result.json")))
    }
}
