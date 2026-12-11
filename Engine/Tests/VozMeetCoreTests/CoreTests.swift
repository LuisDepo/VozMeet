import Foundation
import Testing
@testable import VozMeetCore

private func w(_ t: String, _ s: Double, conf: Float = 1) -> Word {
    Word(text: t, start: s, end: s + 0.3, confidence: conf, speaker: nil, alsoActive: [], recovered: false)
}

@Test func vocabularyFix() {
    #expect(Cleanup.applyVocabulary("la conciliatura de hoy") == "la Consiliatura de hoy")
}

@Test func flagsLowConfidenceEnglishInSpanish() {
    #expect(Cleanup.looksWrongLanguage([w("Okay", 0, conf: 0.4), w("thank", 1, conf: 0.5), w("you", 2, conf: 0.5)], expected: .es))
    #expect(!Cleanup.looksWrongLanguage([w("okay", 0, conf: 0.9), w("entonces", 1), w("la", 2), w("reunión", 3)], expected: .es))
}

@Test func collapsesRepeatsAndPunctuation() {
    let u = { (t: String, s: Double) in Utterance(speaker: "S1", start: s, end: s + 1, text: t, overlapWith: []) }
    let (out, _) = Cleanup.clean([u("hola", 0), u("Hola.", 1), u("...", 2), u("adiós", 3)])
    #expect(out.map(\.text) == ["hola", "adiós"])
}

@Test func wordAttributionPicksLargestOverlap() {
    var words = [w("uno", 1.0), w("dos", 5.0)]
    Attribution.assign(&words, turns: [Turn(speaker: "A", start: 0, end: 3), Turn(speaker: "B", start: 4, end: 8), Turn(speaker: "A", start: 4.9, end: 5.6)])
    #expect(words[0].speaker == "A")
    #expect(words[1].alsoActive.count == 1)
}

@Test func identifierAbstainsWhenAmbiguous() {
    let a: [Float] = [1, 0, 0], b: [Float] = [0.99, 0.14, 0]
    let fp = { (v: [Float]) in Fingerprint(vector: v, seconds: 60, fragments: 5, source: "t", createdAt: .now) }
    let profiles = [VoiceProfile(id: UUID(), name: "A", fingerprints: [fp(a)], createdAt: .now),
                    VoiceProfile(id: UUID(), name: "B", fingerprints: [fp(b)], createdAt: .now)]
    let spk = SpeakerInfo(id: "S1", label: "Hablante 1", speechSeconds: 60, centroid: a, segments: [], name: nil)
    let r = RecordingResult(id: UUID(), sourcePath: "", title: "t", meetingDate: nil, language: .es, durationSeconds: 60,
        processedAt: .now, engine: "", words: [], utterances: [], speakers: [spk],
        quality: QualityReport(declaredSeconds: 0, decodedSeconds: 0, badPackets: 0, speechSeconds: 0, uncoveredSpeechSeconds: 0,
                               recoveredRegions: 0, recoveredWords: 0, repeatRatio: 0, warnings: []), timings: StageTimings())
    #expect(Identifier.suggest(for: r, profiles: profiles).first?.name == nil)
}

@Test func meetingNameFromTeamsFile() {
    let (t, d) = MeetingName.parse(URL(fileURLWithPath: "/x/Consiliatura 20-20261027_095115-Grabación de la reunión.mp4"))
    #expect(t == "Consiliatura 20")
    #expect(d != nil)
}

@Test func docxIsValidZip() {
    let data = Zip.stored([("a.txt", Data("hola".utf8))])
    #expect(data.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]))
    #expect(Zip.crc32(Data("123456789".utf8)) == 0xCBF43926)
}

@Test func languageGuardFlagsInventedEnglish() {
    #expect(LanguageGuard.isForeign("He was the error of the newspaper.", expected: .es))
    #expect(LanguageGuard.isForeign("Okay, thank you. Very much.", expected: .es))
    #expect(LanguageGuard.isForeign("Oké, daar nog even", expected: .es))
    #expect(!LanguageGuard.isForeign("Este es el borrador del acta de Consiliatura número 19", expected: .es))
    #expect(!LanguageGuard.isForeign("Buenos días.", expected: .es))
    #expect(!LanguageGuard.isForeign("Camilo.", expected: .es))
    #expect(!LanguageGuard.isForeign("Okay,", expected: .es))
}

@Test func mergeVoicesAndLearnFingerprint() throws {
    let emb: [Float] = (0..<256).map { Float($0 % 7) - 3 }
    func spk(_ id: String, _ a: Double, _ b: Double) -> SpeakerInfo {
        SpeakerInfo(id: id, label: "Hablante \(id)", speechSeconds: b - a, centroid: emb,
                    segments: [SpeakerSegment(start: a, end: b, embedding: emb, clean: true)], name: nil)
    }
    var r = RecordingResult(
        id: UUID(), sourcePath: "/x.mp4", title: "Prueba", meetingDate: nil, language: .es, durationSeconds: 20,
        processedAt: Date(), engine: "test", words: [],
        utterances: [Utterance(speaker: "A", start: 0, end: 5, text: "hola a todos", overlapWith: []),
                     Utterance(speaker: "B", start: 5.5, end: 10, text: "sigo yo", overlapWith: [])],
        speakers: [spk("A", 0, 5), spk("B", 5.5, 10)],
        quality: QualityReport(declaredSeconds: 20, decodedSeconds: 20, badPackets: 0, speechSeconds: 10,
                               uncoveredSpeechSeconds: 0, recoveredRegions: 0, recoveredWords: 0, repeatRatio: 0, warnings: []),
        timings: StageTimings())
    ResultEditing.merge(&r, voice: "B", into: "A")
    #expect(r.speakers.count == 1)
    #expect(r.utterances.count == 1)
    #expect(r.utterances[0].text == "hola a todos sigo yo")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID()).json")
    let store = try ProfileStore(url: url)
    let n = try ResultEditing.confirm(&r, names: ["A": "Ana Pérez"], profiles: store)
    #expect(n == 1)
    #expect(store.find(name: "ana perez")?.fingerprints.count == 1)
    // Guardar otra vez no duplica la huella.
    #expect(try ResultEditing.confirm(&r, names: ["A": "Ana Pérez"], profiles: store) == 0)
    try? FileManager.default.removeItem(at: url)
}

@Test func splitVoiceSeparatesTwoPeople() {
    let e1: [Float] = (0..<64).map { $0 < 32 ? 1 : 0 }
    let e2: [Float] = (0..<64).map { $0 < 32 ? 0 : 1 }
    var segs: [SpeakerSegment] = []
    var utts: [Utterance] = []
    for k in 0..<8 {
        let a = Double(k) * 5, emb = k % 2 == 0 ? e1 : e2
        segs.append(SpeakerSegment(start: a, end: a + 4, embedding: emb, clean: true))
        utts.append(Utterance(speaker: "S1", start: a, end: a + 4, text: k % 2 == 0 ? "uno" : "dos", overlapWith: []))
    }
    var r = RecordingResult(
        id: UUID(), sourcePath: "/x.mp4", title: "Prueba", meetingDate: nil, language: .es, durationSeconds: 40,
        processedAt: Date(), engine: "test", words: [], utterances: utts,
        speakers: [SpeakerInfo(id: "S1", label: "Hablante 1", speechSeconds: 32, centroid: e1, segments: segs, name: "Ana")],
        quality: QualityReport(declaredSeconds: 40, decodedSeconds: 40, badPackets: 0, speechSeconds: 32,
                               uncoveredSpeechSeconds: 0, recoveredRegions: 0, recoveredWords: 0, repeatRatio: 0, warnings: []),
        timings: StageTimings())
    let new = ResultEditing.split(&r, voice: "S1")
    #expect(new == "S2")
    #expect(r.speakers.count == 2)
    #expect(r.speakers.allSatisfy { $0.name == nil })
    let s1 = Set(r.utterances.filter { $0.speaker == "S1" }.map(\.text))
    let s2 = Set(r.utterances.filter { $0.speaker == "S2" }.map(\.text))
    #expect(s1.count == 1 && s2.count == 1 && s1 != s2)
}

@Test func notebookPackageSplitsByWordsAndTagsUnnamed() {
    func meeting(_ title: String, day: Int, lines: Int) -> RecordingResult {
        let utts = (0..<lines).map { Utterance(speaker: $0 % 2 == 0 ? "S1" : "S2", start: Double($0) * 5, end: Double($0) * 5 + 4,
                                               text: "uno dos tres cuatro cinco seis siete ocho nueve diez", overlapWith: []) }
        var named = SpeakerInfo(id: "S1", label: "Hablante 1", speechSeconds: 10, centroid: [], segments: [], name: "Ana Pérez")
        named.name = "Ana Pérez"
        return RecordingResult(
            id: UUID(), sourcePath: "/x.mp4", title: title,
            meetingDate: Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: day)), language: .es,
            durationSeconds: 100, processedAt: Date(), engine: "test", words: [], utterances: utts,
            speakers: [named, SpeakerInfo(id: "S2", label: "Hablante 2", speechSeconds: 10, centroid: [], segments: [], name: nil)],
            quality: QualityReport(declaredSeconds: 0, decodedSeconds: 0, badPackets: 0, speechSeconds: 0,
                                   uncoveredSpeechSeconds: 0, recoveredRegions: 0, recoveredWords: 0, repeatRatio: 0, warnings: []),
            timings: StageTimings())
    }
    let rs = [meeting("B", day: 9, lines: 300), meeting("A", day: 2, lines: 300), meeting("C", day: 20, lines: 300)]
    let parts = NotebookExport.build(rs, maxWords: 12_000)
    #expect(parts.count == 2)
    #expect(parts[0].meetings == ["A", "B"])
    #expect(parts.allSatisfy { $0.words <= 12_000 })
    #expect(parts[0].text.contains("Ana Pérez: uno"))
    #expect(parts[0].text.contains("Hablante 2 (sin identificar, A)"))
    #expect(!parts[0].text.contains("Participantes"))
}
