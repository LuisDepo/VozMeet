import CoreML
import FluidAudio
import Foundation
import WhisperKit

/// Etapa 1, paso 5 (hipótesis): corre cada motor sobre el mismo tramo y guarda palabras con hablante.
public enum Compare {
    public struct Hypothesis: Codable, Sendable {
        public let system: String
        public let asr: String
        public let diarizer: String
        public let asrSeconds: Double
        public let diarizerSeconds: Double
        public let audioSeconds: Double
        public let words: [TimedWord]
        public let turns: [SpeakerTurn]
    }

    public static func loadWAV(_ url: URL) throws -> [Float] {
        try AudioConverter().resampleAudioFile(url)
    }

    // MARK: ASR

    public static func parakeet(_ clip: [Float], version: AsrModelVersion) async throws -> ([TimedWord], Double) {
        let t0 = Date()
        let repo: Repo = version == .ultra ? .parakeetUltra : .parakeetV3
        let dir = Paths.models.appendingPathComponent(repo.folderName, isDirectory: true)
        let models = try await AsrModels.load(
            from: dir, version: version, encoderPrecision: version == .v3 ? .int8V2 : .int8)
        let asr = AsrManager()
        try await asr.loadModels(models)
        let loadTime = Date().timeIntervalSince(t0)
        let t1 = Date()
        var state = TdtDecoderState.make()
        let r = try await asr.transcribe(clip, decoderState: &state, language: .spanish)
        _ = loadTime
        let words = Draft.words(from: (r.tokenTimings ?? []).map { ($0.token, $0.startTime, $0.endTime) })
        return (words, Date().timeIntervalSince(t1))
    }

    public static func whisper(_ clip: [Float]) async throws -> ([TimedWord], Double) {
        let folder = Paths.whisperBase
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(BenchModel.whisperVariant)")
        let kit = try await WhisperKit(WhisperKitConfig(
            modelFolder: folder.path, tokenizerFolder: Paths.whisperBase, verbose: false,
            prewarm: true, load: true, download: false))
        // Idioma fijo y sin texto previo como condicionamiento (lecciones §6 de la v1).
        let opts = DecodingOptions(
            language: "es", temperature: 0, usePrefillPrompt: true, detectLanguage: false,
            skipSpecialTokens: true, wordTimestamps: true, promptTokens: nil, chunkingStrategy: .vad)
        let t1 = Date()
        let results = await kit.transcribe(audioArrays: [clip], decodeOptions: opts)
        let elapsed = Date().timeIntervalSince(t1)
        var words: [TimedWord] = []
        for res in results.first.flatMap({ $0 }) ?? [] {
            for seg in res.segments {
                for w in seg.words ?? [] {
                    let text = w.word.trimmingCharacters(in: .whitespaces)
                    if text.isEmpty { continue }
                    words.append(TimedWord(text: text, start: Double(w.start), end: Double(w.end), speaker: "?", overlapped: false))
                }
            }
        }
        return (words.sorted { $0.start < $1.start }, elapsed)
    }

    // MARK: Diarización sobre el tramo

    public static func community1(_ clip: [Float]) async throws -> ([SpeakerTurn], Double) {
        let diarizer = OfflineDiarizerManager()
        diarizer.initialize(models: try await OfflineDiarizerModels.load(from: Paths.models))
        let t0 = Date()
        let r = try await diarizer.process(audio: clip)
        let turns = r.segments.map {
            SpeakerTurn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        }
        return (turns.sorted { $0.start < $1.start }, Date().timeIntervalSince(t0))
    }

    public static func nemotron3(_ clip: [Float]) async throws -> ([SpeakerTurn], Double) {
        let models = try await Nemotron3Models.loadFromHuggingFace(config: .offline, cacheDirectory: Paths.models)
        let diar = Nemotron3Diarizer(config: .offline, models: models)
        let t0 = Date()
        let (probs, frames) = try diar.processComplete(clip)
        let segs = Nemotron3Diarizer.segments(probabilities: probs, frameCount: frames)
        let turns = segs.map {
            SpeakerTurn(speaker: "N\($0.speakerIndex)", start: Double($0.startSeconds), end: Double($0.endSeconds))
        }
        return (turns, Date().timeIntervalSince(t0))
    }

    // MARK: Ejecución

    public static func run(meetingWork dir: URL, log: (String) -> Void) async throws -> [Hypothesis] {
        let clip = try loadWAV(dir.appendingPathComponent("tramo.wav"))
        let secs = Double(clip.count) / 16_000
        let fullCtxTurns = try JSONDecoder().decode(
            [SpeakerTurn].self, from: Data(contentsOf: dir.appendingPathComponent("diarizacion_tramo.json")))

        var asrRuns: [(String, [TimedWord], Double)] = []
        for (name, fn) in [
            ("parakeet-ultra", { try await parakeet(clip, version: .ultra) }),
            ("parakeet-v3", { try await parakeet(clip, version: .v3) }),
            ("whisper-turbo", { try await whisper(clip) }),
        ] as [(String, () async throws -> ([TimedWord], Double))] {
            let (w, t) = try await fn()
            log(String(format: "    ASR %@: %d palabras, %.1f s (%.0fx)", name, w.count, t, secs / t))
            asrRuns.append((name, w, t))
        }

        var diarRuns: [(String, [SpeakerTurn], Double)] = [("community1-completa", fullCtxTurns, 0)]
        let (c1, tc1) = try await community1(clip)
        log(String(format: "    Diar community1-tramo: %d voces, %.1f s", Set(c1.map(\.speaker)).count, tc1))
        diarRuns.append(("community1-tramo", c1, tc1))
        let (nm, tnm) = try await nemotron3(clip)
        log(String(format: "    Diar nemotron3-tramo: %d voces, %.1f s", Set(nm.map(\.speaker)).count, tnm))
        diarRuns.append(("nemotron3-tramo", nm, tnm))

        var out: [Hypothesis] = []
        for (asrName, words, ta) in asrRuns {
            for (diarName, turns, td) in diarRuns {
                var w = words
                Draft.assign(&w, turns: turns)
                let h = Hypothesis(
                    system: "\(asrName)+\(diarName)", asr: asrName, diarizer: diarName, asrSeconds: ta,
                    diarizerSeconds: td, audioSeconds: secs, words: w, turns: turns)
                out.append(h)
            }
        }
        let hypDir = dir.appendingPathComponent("hipotesis", isDirectory: true)
        try FileManager.default.createDirectory(at: hypDir, withIntermediateDirectories: true)
        for h in out { try Prepare.writeJSON(h, to: hypDir.appendingPathComponent("\(h.system).json")) }
        return out
    }
}
