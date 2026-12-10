import Foundation

/// Rutas de VozMeet 2.0 (TRASPASO §2): todo fuera de iCloud.
public enum VMPaths {
    public static let appSupport: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VozMeet2", isDirectory: true)
    public static let models = appSupport.appendingPathComponent("Models", isDirectory: true)
    /// Un directorio por grabación procesada, con `result.json` (incluye huellas para identificar después).
    public static let recordings = appSupport.appendingPathComponent("Recordings", isDirectory: true)
}
