import Foundation

/// Título y fecha a partir del nombre que pone Teams:
/// "Consiliatura 20-20261027_095115-Grabación de la reunión.mp4" → ("Consiliatura 20", 2026-10-27 09:51:15).
public enum MeetingName {
    public static func parse(_ url: URL) -> (title: String, date: Date?) {
        let base = url.deletingPathExtension().lastPathComponent
        guard let r = base.range(of: #"-(\d{8})_(\d{6})"#, options: .regularExpression) else { return (base, nil) }
        let title = String(base[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        let digits = base[r].filter(\.isNumber)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyyMMddHHmmss"
        return (title.isEmpty ? base : title, f.date(from: String(digits)))
    }
}
