import Foundation

public struct SpeakerTurn: Codable, Sendable {
    public let speaker: String
    public let start: Double
    public let end: Double
}

public struct WindowChoice: Codable, Sendable {
    public let start: Double
    public let end: Double
    public let overlapSeconds: Double
    public let speechSeconds: Double
    public let speakers: Int
}

public enum OverlapPicker {
    /// Elige la ventana de `length` segundos con más tiempo de habla superpuesta (≥2 hablantes activos).
    /// Desempata por más hablantes distintos. Resolución 0,1 s, paso 1 s.
    public static func bestWindow(turns: [SpeakerTurn], totalSeconds: Double, length: Double = 600) -> WindowChoice {
        let res = 0.1
        let n = Int(totalSeconds / res) + 1
        var active = [Int16](repeating: 0, count: n + 1)
        for t in turns {
            let a = max(0, Int(t.start / res)), b = min(n, Int(t.end / res))
            if b > a { active[a] += 1; active[b] -= 1 }
        }
        var overlapPrefix = [Double](repeating: 0, count: n + 1)
        var speechPrefix = [Double](repeating: 0, count: n + 1)
        var level: Int16 = 0
        for i in 0..<n {
            level += active[i]
            overlapPrefix[i + 1] = overlapPrefix[i] + (level >= 2 ? res : 0)
            speechPrefix[i + 1] = speechPrefix[i] + (level >= 1 ? res : 0)
        }
        let w = min(Int(length / res), n)
        var best = (start: 0, overlap: -1.0, speakers: 0)
        var s = 0
        while s + w <= n {
            let ov = overlapPrefix[s + w] - overlapPrefix[s]
            if ov > best.overlap - 1e-9 {
                let spk = speakersIn(turns, Double(s) * res, Double(s + w) * res)
                if ov > best.overlap + 1e-9 || spk > best.speakers { best = (s, ov, spk) }
            }
            s += Int(1 / res)
        }
        let start = Double(best.start) * res
        return WindowChoice(
            start: start, end: start + Double(w) * res, overlapSeconds: best.overlap,
            speechSeconds: speechPrefix[best.start + w] - speechPrefix[best.start],
            speakers: best.speakers)
    }

    public static func speakersIn(_ turns: [SpeakerTurn], _ a: Double, _ b: Double) -> Int {
        Set(turns.filter { $0.end > a && $0.start < b }.map(\.speaker)).count
    }

    public static func overlapSeconds(_ turns: [SpeakerTurn], total: Double) -> Double {
        bestWindow(turns: turns, totalSeconds: total, length: total).overlapSeconds
    }
}
