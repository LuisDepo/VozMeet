import Foundation

/// Rutas de VozMeet 2.0 (TRASPASO §2): todo fuera de iCloud.
public enum VMPaths {
    /// `VOZMEET_HOME` permite probar una instalación limpia (primera ejecución) sin tocar los datos reales.
    public static let appSupport: URL = ProcessInfo.processInfo.environment["VOZMEET_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VozMeet2", isDirectory: true)
    /// Si faltan los modelos (primera vez en este Mac): se descargan al procesar.
    public static var modelsMissing: Bool {
        let fm = FileManager.default
        return !["parakeet-ultra", "speaker-diarization", "silero-vad"].allSatisfy {
            fm.fileExists(atPath: models.appendingPathComponent($0).path)
        }
    }
    public static let models = appSupport.appendingPathComponent("Models", isDirectory: true)
    /// Un directorio por grabación procesada, con `result.json` (incluye huellas para identificar después).
    public static let recordings = appSupport.appendingPathComponent("Recordings", isDirectory: true)
}
