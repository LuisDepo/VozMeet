import Foundation

/// Rutas fijas de VozMeet 2.0 (ver TRASPASO §2 y §8).
public enum Paths {
    /// ~/Library/Application Support/VozMeet2
    public static let appSupport: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VozMeet2", isDirectory: true)

    /// ~/Library/Application Support/VozMeet2/Models — todos los modelos, fuera de iCloud.
    public static let models: URL = appSupport.appendingPathComponent("Models", isDirectory: true)

    /// Subcarpeta para los modelos de WhisperKit (estructura de Hugging Face).
    public static let whisperBase: URL = models.appendingPathComponent("whisperkit", isDirectory: true)
}
