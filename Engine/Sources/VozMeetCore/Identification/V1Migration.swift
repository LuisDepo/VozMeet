import FluidAudio
import Foundation
import SQLite3

/// Migración de perfiles de la v1 (§4.6): las huellas ECAPA 192-d no son compatibles, así que se recalculan
/// con WeSpeaker a partir de los segmentos con nombre confirmado y los WAV de `~/VozMeet/data/processed/`.
/// La base de la v1 NUNCA se modifica: se copia a un archivo temporal y se lee la copia.
public enum V1Migration {
    public struct Entry: Sendable {
        public let recordingId: Int
        public let person: String
        public let fingerprint: Fingerprint
    }

    struct Seg { let rec: Int; let person: String; let start: Double; let end: Double }

    public static func readConfirmedSegments(dbPath: String) throws -> (segs: [Int: [(String, Double, Double)]], wavs: [Int: String]) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("vozmeet-v1-\(UUID().uuidString).db")
        try FileManager.default.copyItem(atPath: dbPath, toPath: tmp.path)
        for ext in ["-wal", "-shm"] where FileManager.default.fileExists(atPath: dbPath + ext) {
            try? FileManager.default.copyItem(atPath: dbPath + ext, toPath: tmp.path + ext)
        }
        defer { for ext in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: tmp.path + ext) } }
        var db: OpaquePointer?
        // Se abre la COPIA en lectura-escritura: una base en modo WAL sin -shm no abre en solo lectura.
        guard sqlite3_open_v2(tmp.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            throw VMError.message("No se pudo abrir la copia de la base de la v1")
        }
        defer { sqlite3_close(db) }
        func query(_ sql: String, _ row: (OpaquePointer) -> Void) throws {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
                throw VMError.message(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(st) }
            while sqlite3_step(st) == SQLITE_ROW { row(st!) }
        }
        var wavs: [Int: String] = [:]
        try query("SELECT id, processed_path FROM recordings") { st in
            let id = Int(sqlite3_column_int(st, 0))
            if let c = sqlite3_column_text(st, 1) { wavs[id] = String(cString: c) }
        }
        var segs: [Int: [(String, Double, Double)]] = [:]
        try query("""
            SELECT s.recording_id, sp.display_name, s.start_time, s.end_time
            FROM segments s
            JOIN recording_speakers rs ON rs.recording_id = s.recording_id AND rs.raw_label = s.raw_speaker_label
            JOIN speakers sp ON sp.id = rs.speaker_id
            WHERE rs.confirmed_by_user = 1
            """) { st in
            let rec = Int(sqlite3_column_int(st, 0))
            let name = String(cString: sqlite3_column_text(st, 1))
            segs[rec, default: []].append((name, sqlite3_column_double(st, 2), sqlite3_column_double(st, 3)))
        }
        return (segs, wavs)
    }

    /// Calcula una huella por (grabación, persona).
    public static func fingerprints(dbPath: String, processedDir: URL, log: (String) -> Void) async throws -> [Entry] {
        let (segs, wavs) = try readConfirmedSegments(dbPath: dbPath)
        let diarizer = OfflineDiarizerManager()
        diarizer.initialize(models: try await OfflineDiarizerModels.load(from: VMPaths.models))
        var out: [Entry] = []
        for rec in segs.keys.sorted() {
            var wav = wavs[rec].map { URL(fileURLWithPath: $0) } ?? processedDir.appendingPathComponent("recording_\(rec).wav")
            if !FileManager.default.fileExists(atPath: wav.path) { wav = processedDir.appendingPathComponent("recording_\(rec).wav") }
            guard FileManager.default.fileExists(atPath: wav.path) else { log("  grabación \(rec): sin WAV, se omite"); continue }
            let audio = try await TolerantAudioDecoder.decode(wav)
            let total = audio.seconds
            let byPerson = Dictionary(grouping: segs[rec]!, by: { $0.0 })
            for (person, list) in byPerson.sorted(by: { $0.key < $1.key }) {
                // Fragmentos ≥ 1,5 s, recortando 0,2 s en los bordes (evita colas de otros hablantes); hasta ~120 s.
                var cand: [(Double, Double)] = []
                for item in list {
                    let a: Double = max(0, item.1 + 0.2)
                    let b: Double = min(total, item.2 - 0.2)
                    if b - a >= 1.5 { cand.append((a, b)) }
                }
                cand.sort { (x: (Double, Double), y: (Double, Double)) -> Bool in (x.1 - x.0) > (y.1 - y.0) }
                var spans: [Range<TimeInterval>] = []
                var secs = 0.0
                for c in cand where secs < 120 { spans.append(c.0..<c.1); secs += c.1 - c.0 }
                guard !spans.isEmpty else { continue }
                let embs = try await diarizer.embedSpans(audioSource: ArrayAudioSampleSource(samples: audio.samples), spans: spans)
                let (v, kept) = Vec.robustMean(embs)
                out.append(Entry(recordingId: rec, person: person, fingerprint: Fingerprint(
                    vector: v, seconds: secs, fragments: kept, source: "v1 grabación \(rec)", createdAt: Date())))
            }
            log("  grabación \(rec): \(byPerson.count) personas")
        }
        return out
    }

    /// Variante B: diariza el WAV con Community-1 (segmentos limpios, sin superposición) y da a cada voz
    /// el nombre confirmado en la v1 que más tiempo comparte con ella (si domina ≥ 60 %).
    public static func fingerprintsV2Diarization(dbPath: String, processedDir: URL, knownCount: Bool = false, log: (String) -> Void) async throws -> [Entry] {
        let (segs, wavs) = try readConfirmedSegments(dbPath: dbPath)
        let models = try await OfflineDiarizerModels.load(from: VMPaths.models)
        var out: [Entry] = []
        for rec in segs.keys.sorted() {
            var wav = wavs[rec].map { URL(fileURLWithPath: $0) } ?? processedDir.appendingPathComponent("recording_\(rec).wav")
            if !FileManager.default.fileExists(atPath: wav.path) { wav = processedDir.appendingPathComponent("recording_\(rec).wav") }
            guard FileManager.default.fileExists(atPath: wav.path) else { log("  grabación \(rec): sin WAV, se omite"); continue }
            let audio = try await TolerantAudioDecoder.decode(wav)
            var cfg = OfflineDiarizerConfig()
            // Con lista de asistentes, el número de voces se conoce (§4.3).
            if knownCount { cfg.clustering.numSpeakers = Set(segs[rec]!.map(\.0)).count }
            let d = OfflineDiarizerManager(config: cfg)
            d.initialize(models: models)
            let res = try await d.process(audio: audio.samples)
            let turns = res.segments.map { Turn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds)) }
            let v1 = segs[rec]!
            var named: [String: [[Float]]] = [:]
            var namedSecs: [String: Double] = [:]
            for spk in Set(turns.map(\.speaker)) {
                var share: [String: Double] = [:]
                var tot = 0.0
                for t in turns where t.speaker == spk {
                    for (name, a, b) in v1 {
                        let ov = min(t.end, b) - max(t.start, a)
                        if ov > 0 { share[name, default: 0] += ov; tot += ov }
                    }
                }
                guard let top = share.max(by: { $0.value < $1.value }), tot > 0, top.value / tot >= 0.6 else { continue }
                let clean = res.segments.filter { seg in
                    seg.speakerId == spk && seg.durationSeconds >= 1.0 && !seg.embedding.isEmpty
                        && !turns.contains { $0.speaker != spk && $0.end > Double(seg.startTimeSeconds) && $0.start < Double(seg.endTimeSeconds) }
                }.sorted { $0.durationSeconds > $1.durationSeconds }
                var secs = namedSecs[top.key] ?? 0
                for seg in clean where secs < 120 {
                    named[top.key, default: []].append(seg.embedding); secs += Double(seg.durationSeconds)
                }
                namedSecs[top.key] = secs
            }
            for (person, embs) in named where !embs.isEmpty {
                let (v, kept) = Vec.robustMean(embs)
                out.append(Entry(recordingId: rec, person: person, fingerprint: Fingerprint(
                    vector: v, seconds: namedSecs[person] ?? 0, fragments: kept, source: "v1 grabación \(rec)", createdAt: Date())))
            }
            log("  grabación \(rec): \(named.count) personas (diarización v2)")
        }
        return out
    }

    /// Diagnóstico: para cada consulta, mejor puntaje de la persona correcta y del mejor impostor.
    public static func diagnose(_ entries: [Entry], score: ([Float], [Fingerprint]) -> Float) -> [(String, Float, Float, String)] {
        var out: [(String, Float, Float, String)] = []
        for q in entries {
            let others = entries.filter { $0.recordingId != q.recordingId }
            let byPerson = Dictionary(grouping: others, by: \.person)
            guard let genuine = byPerson[q.person] else { continue }
            let g = score(q.fingerprint.vector, genuine.map(\.fingerprint))
            var bestImp: (String, Float) = ("", -1)
            for (name, es) in byPerson where name != q.person {
                let sc = score(q.fingerprint.vector, es.map(\.fingerprint))
                if sc > bestImp.1 { bestImp = (name, sc) }
            }
            out.append((q.person, g, bestImp.1, bestImp.0))
        }
        return out
    }

    /// Calibración "dejando una grabación fuera": perfiles con las demás grabaciones, consulta con esta.
    public struct CalibrationRow: Sendable {
        public let threshold: Float, margin: Float, withAttendees: Bool
        public let correct: Int, wrong: Int, abstained: Int, known: Int, unknown: Int
    }

    public static func calibrate(_ entries: [Entry], thresholds: [Float], margins: [Float]) -> [CalibrationRow] {
        let recs = Set(entries.map(\.recordingId)).sorted()
        var rows: [CalibrationRow] = []
        for withAtt in [false, true] {
            for t in thresholds {
                for m in margins {
                    var correct = 0, wrong = 0, abst = 0, known = 0, unknown = 0
                    var settings = IdentificationSettings()
                    settings.threshold = t; settings.margin = m; settings.minCleanSeconds = 0
                    for r in recs {
                        let others = entries.filter { $0.recordingId != r }
                        var profiles: [VoiceProfile] = []
                        for (name, es) in Dictionary(grouping: others, by: \.person) {
                            profiles.append(VoiceProfile(id: UUID(), name: name, fingerprints: es.map(\.fingerprint), createdAt: Date()))
                        }
                        let query = entries.filter { $0.recordingId == r }
                        let speakers = query.enumerated().map { i, e in
                            SpeakerInfo(id: "Q\(i)", label: e.person, speechSeconds: e.fingerprint.seconds,
                                        centroid: e.fingerprint.vector, segments: [], name: nil)
                        }
                        let fake = RecordingResult(
                            id: UUID(), sourcePath: "", title: "r\(r)", meetingDate: nil, language: .es, durationSeconds: 0,
                            processedAt: Date(), engine: "", words: [], utterances: [], speakers: speakers,
                            quality: QualityReport(declaredSeconds: 0, decodedSeconds: 0, badPackets: 0, speechSeconds: 0,
                                                   uncoveredSpeechSeconds: 0, recoveredRegions: 0, recoveredWords: 0,
                                                   repeatRatio: 0, warnings: []),
                            timings: StageTimings())
                        let names = Set(query.map(\.person))
                        let att = withAtt ? Set(profiles.filter { names.contains($0.name) }.map(\.id)) : nil
                        for s in Identifier.suggest(for: fake, profiles: profiles, attendees: att, settings: settings) {
                            let truth = speakers.first { $0.id == s.speakerId }!.label
                            let isKnown = profiles.contains { $0.name == truth }
                            if isKnown { known += 1 } else { unknown += 1 }
                            if let n = s.name { if n == truth { correct += 1 } else { wrong += 1 } } else { abst += 1 }
                        }
                    }
                    rows.append(CalibrationRow(threshold: t, margin: m, withAttendees: withAtt, correct: correct,
                                               wrong: wrong, abstained: abst, known: known, unknown: unknown))
                }
            }
        }
        return rows
    }
}
