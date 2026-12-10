import Testing
@testable import BenchCore

@Test func joinsSubwordsAndSplitsDigits() {
    let w = Draft.words(from: [("▁en", 0, 0.1), ("20", 0.1, 0.2), ("▁mil", 0.2, 0.3), ("▁con", 0.3, 0.4), ("sili", 0.4, 0.5), ("atura", 0.5, 0.6)])
    #expect(w.map(\.text) == ["en", "20", "mil", "consiliatura"])
}

@Test func picksWindowWithMostOverlap() {
    let turns = [
        SpeakerTurn(speaker: "A", start: 0, end: 100),
        SpeakerTurn(speaker: "B", start: 50, end: 60),
        SpeakerTurn(speaker: "A", start: 200, end: 300),
        SpeakerTurn(speaker: "B", start: 210, end: 240),
    ]
    let win = OverlapPicker.bestWindow(turns: turns, totalSeconds: 300, length: 60)
    #expect(win.start >= 180 && win.start <= 210)
    #expect(abs(win.overlapSeconds - 30) < 0.5)
}
