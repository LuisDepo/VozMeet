import CoreML
import FluidAudio
import Foundation

public struct ProcessOptions: Sendable {
    public var language: TranscriptionLanguage = .es
    /// Número exacto de hablantes si se conoce (lista de asistentes, §4.3); si no, límites opcionales.
    public var numSpeakers: Int? = nil
    public var minSpeakers: Int? = nil
    public var maxSpeakers: Int? = nil
    public var vocabulary: [String: String] = Cleanup.defaultVocabulary
    public init() {}
}

public enum Stage: String, Sendable {
    case checking = "Revisando el archivo…"
    case decoding = "Leyendo el audio…"
    case detectingSpeech = "Detectando voz…"
    case diarizing = "Separando voces…"
    case transcribing = "Transcribiendo…"
    case recovering = "Revisando huecos…"
    case finishing = "Terminando…"
}

/// Motor de VozMeet 2.0: un solo objeto con los modelos cargados para toda la cola (§6).
public actor Pipeline {
    private var asr: AsrManager?
    private var diarizerModels: OfflineDiarizerModels?
    private var vad: VadManager?

    public init() {}

    public func loadModels() async throws {
        if asr == nil {
            let dir = VMPaths.models.appendingPathComponent(Repo.parakeetUltra.folderName, isDirectory: true)
            let models = try await AsrModels.downloadAndLoad(to: dir, version: .ultra)
            let m = AsrManager()
            try await m.loadModels(models)
            asr = m
        }
        if diarizerModels == nil { diarizerModels = try await OfflineDiarizerModels.load(from: VMPaths.models) }
        if vad == nil { vad = try await VadManager(modelDirectory: VMPaths.appSupport) }
    }

    /// Revisión rápida antes de encolar (§6): el archivo debe tener audio decodificable.
    public static func healthCheck(_ audio: DecodedAudio) -> (ok: Bool, warnings: [String]) {
        var warnings: [String] = []
        let total = max(audio.goodPackets + audio.badPackets, 1)
        if audio.seconds < 10 {
            return (false, ["El archivo no tiene audio utilizable (\(Int(audio.seconds)) s)."])
        }
        if Double(audio.badPackets) / Double(total) >= 0.01 {
            return (false, ["El archivo está dañado: \(audio.badPackets) de \(total) bloques de audio no se pueden leer."])
        }
        if audio.declaredSeconds > 0, abs(audio.declaredSeconds - audio.seconds) / audio.declaredSeconds > 0.02 {
            warnings.append("El archivo dice durar \(Format.hms(audio.declaredSeconds)) pero solo tiene \(Format.hms(audio.seconds)) de audio (copia incompleta o índice dañado de Teams). Se procesó todo el audio real.")
        }
        if audio.badPackets > 0 {
            warnings.append("Se saltaron \(audio.badPackets) bloques de audio dañados (\(String(format: "%.2f", Double(audio.badPackets) * 0.064)) s aprox.).")
        }
        return (true, warnings)
    }

    public func process(
        _ url: URL, options: ProcessOptions = ProcessOptions(),
        progress: @Sendable @escaping (Stage, Double) -> Void = { _, _ in }
    ) async throws -> RecordingResult {
        try await loadModels()
        guard let asr, let diarizerModels, let vad else { throw VMError.message("Modelos no cargados") }
        var timings = StageTimings()
        let tStart = Date()

        // 1. Audio
        progress(.decoding, 0)
        var t = Date()
        let audio = try await TolerantAudioDecoder.decode(url)
        timings.decode = Date().timeIntervalSince(t)
        progress(.checking, 0)
        let health = Self.healthCheck(audio)
        guard health.ok else { throw VMError.message(health.warnings.joined(separator: " ")) }
        var warnings = health.warnings
        let samples = audio.samples
        let total = audio.seconds

        // 2. VAD (para revisar huecos; Parakeet no inventa texto en silencios)
        progress(.detectingSpeech, 0)
        t = Date()
        var vadCfg = VadSegmentationConfig.default
        vadCfg.minSilenceDuration = 0.7
        vadCfg.speechPadding = 0.3
        let speech = Self.mergeGaps(try await vad.segmentSpeech(samples, config: vadCfg), maxGap: 1.0)
        timings.vad = Date().timeIntervalSince(t)
        let speechSeconds = speech.reduce(0) { $0 + $1.1 - $1.0 }

        // 3. Diarización (Community-1, conserva superposición)
        progress(.diarizing, 0)
        t = Date()
        var dcfg = OfflineDiarizerConfig()
        dcfg.clustering.numSpeakers = options.numSpeakers
        dcfg.clustering.minSpeakers = options.minSpeakers
        dcfg.clustering.maxSpeakers = options.maxSpeakers
        let diarizer = OfflineDiarizerManager(config: dcfg)
        diarizer.initialize(models: diarizerModels)
        let diar = try await diarizer.process(audio: samples) { done, all in
            progress(.diarizing, all > 0 ? Double(done) / Double(all) : 0)
        }
        timings.diarize = Date().timeIntervalSince(t)
        let turns = diar.segments.map {
            Turn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        }.sorted { $0.start < $1.start }

        // 4. Transcripción (Parakeet Ultra, idioma fijo)
        progress(.transcribing, 0)
        t = Date()
        let lang: Language = options.language == .es ? .spanish : .english
        var state = TdtDecoderState.make()
        let r = try await asr.transcribe(samples, decoderState: &state, language: lang)
        var words = Self.words(from: r.tokenTimings ?? [], offset: 0)
        timings.transcribe = Date().timeIntervalSince(t)

        // 5. Recuperación de huecos: voz ≥ 4 s sin texto → segunda pasada solo ahí (§6)
        progress(.recovering, 0)
        t = Date()
        let gaps = Self.uncoveredSpeech(speech: speech, words: words, minGap: 4.0)
        var recoveredWords = 0
        for (i, g) in gaps.enumerated() {
            progress(.recovering, Double(i) / Double(max(gaps.count, 1)))
            let a = max(0, Int((g.0 - 0.5) * 16_000)), b = min(samples.count, Int((g.1 + 0.5) * 16_000))
            guard b - a > 16_000 else { continue }
            var st = TdtDecoderState.make()
            let rr = try await asr.transcribe(Array(samples[a..<b]), decoderState: &st, language: lang)
            var found = Self.words(from: rr.tokenTimings ?? [], offset: Double(a) / 16_000)
                .filter { $0.start >= g.0 - 0.3 && $0.end <= g.1 + 0.3 }
            for k in found.indices { found[k].recovered = true }
            recoveredWords += found.count
            words.append(contentsOf: found)
        }
        words.sort { $0.start < $1.start }

        // 5b. Idioma: Parakeet no se puede forzar a un idioma y en voz poco inteligible escribe
        // frases de otro (inglés, portugués…). Cada tramo ajeno se vuelve a transcribir con 15 s de
        // contexto centrado; si sigue sin ser del idioma elegido queda como [inaudible].
        var foreign = LanguageGuard.foreignRuns(words, expected: options.language)
        var fixedRuns = 0, inaudibleRuns = 0
        while let run = foreign.popLast() {  // de atrás hacia adelante: los índices previos no cambian
            let a0 = words[run.lowerBound].start, b0 = words[run.upperBound - 1].end
            let mid = (a0 + b0) / 2
            let half = max(7.5, (b0 - a0) / 2 + 2)
            let a = max(0, Int((mid - half) * 16_000)), b = min(samples.count, Int((mid + half) * 16_000))
            var st = TdtDecoderState.make()
            let rr = try await asr.transcribe(Array(samples[a..<b]), decoderState: &st, language: lang)
            var repl = Self.words(from: rr.tokenTimings ?? [], offset: Double(a) / 16_000)
                .filter { $0.start >= a0 - 0.25 && $0.end <= b0 + 0.25 }
            let text = repl.map(\.text).joined(separator: " ")
            if repl.isEmpty || LanguageGuard.isForeign(text, expected: options.language)
                || !LanguageGuard.foreignRuns(repl, expected: options.language).isEmpty {
                repl = [Word(text: LanguageGuard.inaudible, start: a0, end: b0, confidence: 0,
                             speaker: nil, alsoActive: [], recovered: false)]
                inaudibleRuns += 1
            } else {
                for k in repl.indices { repl[k].recovered = words[run.lowerBound].recovered }
                fixedRuns += 1
            }
            words.replaceSubrange(run, with: repl)
        }
        words.sort { $0.start < $1.start }
        timings.recover = Date().timeIntervalSince(t)
        let stillUncovered = Self.uncoveredSpeech(speech: speech, words: words, minGap: 4.0)
            .reduce(0) { $0 + $1.1 - $1.0 }
        if stillUncovered > 30 || (speechSeconds > 0 && stillUncovered / speechSeconds > 0.03) {
            warnings.append("Quedan \(Format.hms(stillUncovered)) de voz sin texto (\(String(format: "%.1f", 100 * stillUncovered / max(speechSeconds, 1)))% de la voz). Revisa esos tramos.")
        }

        // 6. Atribución palabra por palabra, intervenciones y limpieza
        progress(.finishing, 0)
        Attribution.assign(&words, turns: turns)
        let (utts, repeatRatio) = Cleanup.clean(Attribution.utterances(words, language: options.language), vocab: options.vocabulary, language: options.language)
        if fixedRuns + inaudibleRuns > 0 {
            warnings.append("\(fixedRuns + inaudibleRuns) tramos salieron en otro idioma: \(fixedRuns) se corrigieron con más contexto y \(inaudibleRuns) quedaron como \(LanguageGuard.inaudible) (voz poco clara).")
        }
        if utts.count >= 20, repeatRatio > 0.2 {
            warnings.append("Posible transcripción defectuosa: \(Int(repeatRatio * 100))% de líneas repetidas antes de limpiar.")
        }
        let speakers = Self.speakerInfo(diar: diar, turns: turns, words: words)

        let (title, date) = MeetingName.parse(url)
        timings.total = Date().timeIntervalSince(tStart)
        return RecordingResult(
            id: UUID(), sourcePath: url.path, title: title, meetingDate: date, language: options.language,
            durationSeconds: total, processedAt: Date(),
            engine: "FluidAudio 0.18.6 · Parakeet Ultra · pyannote Community-1",
            words: words, utterances: utts, speakers: speakers,
            quality: QualityReport(
                declaredSeconds: audio.declaredSeconds, decodedSeconds: total, badPackets: audio.badPackets,
                speechSeconds: speechSeconds, uncoveredSpeechSeconds: stillUncovered, recoveredRegions: gaps.count,
                recoveredWords: recoveredWords, repeatRatio: repeatRatio, warnings: warnings),
            timings: timings)
    }

    // MARK: Ayudas

    static func words(from tokens: [TokenTiming], offset: Double) -> [Word] {
        var out: [Word] = []
        for tk in tokens {
            let startsWord = tk.token.hasPrefix("▁") || tk.token.hasPrefix(" ")
            let clean = tk.token.replacingOccurrences(of: "▁", with: "").trimmingCharacters(in: .whitespaces)
            if clean.isEmpty { continue }
            let digitAfterLetter = clean.first?.isNumber == true && out.last?.text.last?.isLetter == true
            if startsWord || out.isEmpty || digitAfterLetter {
                out.append(Word(text: clean, start: tk.startTime + offset, end: tk.endTime + offset,
                                confidence: tk.confidence, speaker: nil, alsoActive: [], recovered: false))
            } else {
                out[out.count - 1].text += clean
                out[out.count - 1].end = tk.endTime + offset
                out[out.count - 1].confidence = min(out[out.count - 1].confidence, tk.confidence)
            }
        }
        return out
    }

    static func mergeGaps(_ segs: [VadSegment], maxGap: Double) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        for s in segs.sorted(by: { $0.startTime < $1.startTime }) {
            if let last = out.last, s.startTime - last.1 < maxGap { out[out.count - 1].1 = max(last.1, s.endTime) }
            else { out.append((s.startTime, s.endTime)) }
        }
        return out
    }

    /// Tramos dentro de la voz detectada sin ninguna palabra durante al menos `minGap` segundos.
    static func uncoveredSpeech(speech: [(Double, Double)], words: [Word], minGap: Double) -> [(Double, Double)] {
        var gaps: [(Double, Double)] = []
        var wi = 0
        let ws = words.sorted { $0.start < $1.start }
        for (a, b) in speech {
            var cursor = a
            while wi < ws.count, ws[wi].end < a { wi += 1 }
            var k = wi
            while k < ws.count, ws[k].start < b {
                if ws[k].start - cursor >= minGap { gaps.append((cursor, ws[k].start)) }
                cursor = max(cursor, ws[k].end)
                k += 1
            }
            if b - cursor >= minGap { gaps.append((cursor, b)) }
        }
        return gaps
    }

    static func speakerInfo(diar: DiarizationResult, turns: [Turn], words: [Word]) -> [SpeakerInfo] {
        // Orden de aparición en el texto → "Hablante 1, 2, …"
        var order: [String] = []
        for w in words { if let s = w.speaker, !order.contains(s) { order.append(s) } }
        for t in turns where !order.contains(t.speaker) { order.append(t.speaker) }
        return order.enumerated().map { idx, id in
            let segs = diar.segments.filter { $0.speakerId == id }.map { seg -> SpeakerSegment in
                let a = Double(seg.startTimeSeconds), b = Double(seg.endTimeSeconds)
                let clean = !turns.contains { $0.speaker != id && $0.end > a && $0.start < b }
                return SpeakerSegment(start: a, end: b, embedding: seg.embedding, clean: clean)
            }
            return SpeakerInfo(
                id: id, label: "Hablante \(idx + 1)", speechSeconds: segs.reduce(0) { $0 + $1.end - $1.start },
                centroid: diar.speakerDatabase?[id] ?? [], segments: segs, name: nil)
        }
    }
}

public enum Format {
    public static func hms(_ t: Double) -> String {
        let s = Int(t.rounded(.down))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }
}
