import Testing
@testable import BenchCore

private func hyp(_ words: [(String, Double, String)], turns: [SpeakerTurn], secs: Double) -> Compare.Hypothesis {
    Compare.Hypothesis(
        system: "t", asr: "a", diarizer: "d", asrSeconds: 1, diarizerSeconds: 1, audioSeconds: secs,
        words: words.map { TimedWord(text: $0.0, start: $0.1, end: $0.1 + 0.3, speaker: $0.2, overlapped: false) },
        turns: turns)
}

@Test func perfectHypothesisScoresZero() {
    let ref = Scoring.parseReference("""
    # comentario
    [00:00:00] Ana: hola cómo están
    [00:00:10] [*] Luis: bien, gracias
    """)
    #expect(ref.count == 2)
    let h = hyp([("Hola", 0, "S1"), ("como", 1, "S1"), ("están", 2, "S1"), ("bien", 10, "S2"), ("gracias", 11, "S2")],
                turns: [SpeakerTurn(speaker: "S1", start: 0, end: 10), SpeakerTurn(speaker: "S2", start: 10, end: 20)],
                secs: 20)
    let s = Scoring.score(h, reference: ref)
    #expect(s.wer == 0)
    #expect(s.cpwer == 0)
    #expect(s.wder == 0)
    #expect(s.mapping == ["S1": "Ana", "S2": "Luis"])
}

@Test func swappedSpeakerCountsInCpwerNotWer() {
    let ref = Scoring.parseReference("[00:00:00] Ana: uno dos\n[00:00:05] Luis: tres cuatro")
    let h = hyp([("uno", 0, "S1"), ("dos", 1, "S2"), ("tres", 5, "S2"), ("cuatro", 6, "S2")],
                turns: [SpeakerTurn(speaker: "S1", start: 0, end: 1), SpeakerTurn(speaker: "S2", start: 1, end: 10)], secs: 10)
    let s = Scoring.score(h, reference: ref)
    #expect(s.wer == 0)
    #expect(abs(s.cpwer - 0.5) < 1e-9)  // "dos" falta en Ana y sobra en Luis
    #expect(abs(s.wder - 0.25) < 1e-9)
}

@Test func hungarianFindsOptimum() {
    #expect(Scoring.hungarian([[4, 1, 3], [2, 0, 5], [3, 2, 2]]) == [1, 0, 2])
}
