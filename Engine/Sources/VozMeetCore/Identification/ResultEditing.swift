import Foundation

/// Cambios del usuario sobre un resultado: unir voces, nombrar y aprender huellas (§4.5, §6).
public enum ResultEditing {
    /// Une la voz `a` dentro de `b` (misma persona que la diarización separó).
    public static func merge(_ r: inout RecordingResult, voice a: String, into b: String) {
        guard a != b, let ia = r.speakers.firstIndex(where: { $0.id == a }),
              let ib = r.speakers.firstIndex(where: { $0.id == b }) else { return }
        for i in r.words.indices {
            if r.words[i].speaker == a { r.words[i].speaker = b }
            r.words[i].alsoActive = Array(Set(r.words[i].alsoActive.map { $0 == a ? b : $0 })).filter { $0 != r.words[i].speaker }
        }
        for i in r.utterances.indices {
            if r.utterances[i].speaker == a { r.utterances[i].speaker = b }
            r.utterances[i].overlapWith = Array(Set(r.utterances[i].overlapWith.map { $0 == a ? b : $0 }))
                .filter { $0 != r.utterances[i].speaker }.sorted()
        }
        let sa = r.speakers[ia]
        var sb = r.speakers[ib]
        sb.segments = (sb.segments + sa.segments).sorted { $0.start < $1.start }
        let wa = sa.speechSeconds, wb = sb.speechSeconds
        if !sa.centroid.isEmpty, !sb.centroid.isEmpty, wa + wb > 0 {
            sb.centroid = Vec.normalized(zip(sa.centroid, sb.centroid).map { Float(wa) * $0 + Float(wb) * $1 })
        }
        sb.speechSeconds = wa + wb
        if sb.name == nil { sb.name = sa.name }
        r.speakers[ib] = sb
        r.speakers.remove(at: ia)
        // Unir líneas seguidas que ahora son del mismo hablante.
        var merged: [Utterance] = []
        for u in r.utterances {
            if var last = merged.last, last.speaker == u.speaker, u.start - last.end < 1.5, u.end - last.start < 60 {
                last.text += " " + u.text; last.end = u.end
                last.overlapWith = Array(Set(last.overlapWith + u.overlapWith)).sorted()
                merged[merged.count - 1] = last
            } else { merged.append(u) }
        }
        r.utterances = merged
        r.confirmedSpeakers = r.confirmedSpeakers?.filter { $0 != a }
    }

    /// Divide una voz en dos cuando la diarización juntó a dos personas (agrupa sus tramos
    /// por huella en 2 grupos). Las dos voces quedan sin nombre para que el usuario las escuche y nombre.
    /// - Returns: el id de la voz nueva, o nil si no hay tramos suficientes para separar.
    @discardableResult
    public static func split(_ r: inout RecordingResult, voice v: String) -> String? {
        guard let iv = r.speakers.firstIndex(where: { $0.id == v }) else { return nil }
        let segs = r.speakers[iv].segments
        let idx = segs.indices.filter { !segs[$0].embedding.isEmpty }
        guard idx.count >= 4 else { return nil }
        func dur(_ i: Int) -> Float { Float(max(0.1, segs[i].end - segs[i].start)) }
        // Semillas: el tramo más largo y el más distinto a él.
        let a0 = idx.max { dur($0) < dur($1) }!
        let b0 = idx.min { Vec.cosine(segs[$0].embedding, segs[a0].embedding) < Vec.cosine(segs[$1].embedding, segs[a0].embedding) }!
        var ca = Vec.normalized(segs[a0].embedding), cb = Vec.normalized(segs[b0].embedding)
        var inB = Set<Int>()
        for _ in 0..<15 {
            let next = Set(idx.filter { Vec.cosine(segs[$0].embedding, cb) > Vec.cosine(segs[$0].embedding, ca) })
            func centroid(_ ids: [Int]) -> [Float] {
                guard let n = ids.first.map({ segs[$0].embedding.count }) else { return [] }
                var acc = [Float](repeating: 0, count: n)
                for i in ids { let w = dur(i); for k in 0..<n { acc[k] += w * segs[i].embedding[k] } }
                return Vec.normalized(acc)
            }
            ca = centroid(idx.filter { !next.contains($0) }); cb = centroid(Array(next))
            if next == inB { break }
            inB = next
        }
        let secsB = inB.reduce(0.0) { $0 + segs[$1].end - segs[$1].start }
        let secsA = idx.filter { !inB.contains($0) }.reduce(0.0) { $0 + segs[$1].end - segs[$1].start }
        guard secsB >= 2, secsA >= 2, !ca.isEmpty, !cb.isEmpty else { return nil }
        // Tramos sin huella: al grupo del tramo con huella más cercano en el tiempo.
        func group(_ i: Int) -> Bool {
            if !segs[i].embedding.isEmpty { return inB.contains(i) }
            let mid = (segs[i].start + segs[i].end) / 2
            let near = idx.min { abs((segs[$0].start + segs[$0].end) / 2 - mid) < abs((segs[$1].start + segs[$1].end) / 2 - mid) }!
            return inB.contains(near)
        }
        let segsB = segs.indices.filter { group($0) }.map { segs[$0] }
        let segsA = segs.indices.filter { !group($0) }.map { segs[$0] }
        let n = (r.speakers.compactMap { Int($0.id.dropFirst()) }.max() ?? r.speakers.count) + 1
        let newID = "S\(n)"
        let labelN = (r.speakers.compactMap { Int($0.label.replacingOccurrences(of: "Hablante ", with: "")) }.max() ?? r.speakers.count) + 1
        func belongsToB(_ a: Double, _ b: Double) -> Bool {
            func overlap(_ ss: [SpeakerSegment]) -> Double { ss.reduce(0) { $0 + max(0, min(b, $1.end) - max(a, $1.start)) } }
            let oa = overlap(segsA), ob = overlap(segsB)
            if oa == 0 && ob == 0 {
                let mid = (a + b) / 2
                let da = segsA.map { abs(($0.start + $0.end) / 2 - mid) }.min() ?? .infinity
                let db = segsB.map { abs(($0.start + $0.end) / 2 - mid) }.min() ?? .infinity
                return db < da
            }
            return ob > oa
        }
        for i in r.words.indices where r.words[i].speaker == v && belongsToB(r.words[i].start, r.words[i].end) {
            r.words[i].speaker = newID
        }
        for i in r.utterances.indices where r.utterances[i].speaker == v && belongsToB(r.utterances[i].start, r.utterances[i].end) {
            r.utterances[i].speaker = newID
        }
        var sa = r.speakers[iv]
        sa.segments = segsA; sa.centroid = ca; sa.speechSeconds = segsA.reduce(0) { $0 + $1.end - $1.start }; sa.name = nil
        let sb = SpeakerInfo(id: newID, label: "Hablante \(labelN)", speechSeconds: segsB.reduce(0) { $0 + $1.end - $1.start },
                             centroid: cb, segments: segsB, name: nil)
        r.speakers[iv] = sa
        r.speakers.insert(sb, at: iv + 1)
        r.confirmedSpeakers = r.confirmedSpeakers?.filter { $0 != v }
        return newID
    }

    /// Aplica los nombres elegidos y guarda la huella de cada voz nombrada en su perfil,
    /// para reconocerla en reuniones futuras. Una voz ya aprendida no se vuelve a sumar.
    /// - Returns: cuántas huellas nuevas se guardaron.
    @discardableResult
    public static func confirm(_ r: inout RecordingResult, names: [String: String?], profiles: ProfileStore) throws -> Int {
        var learned = Set(r.confirmedSpeakers ?? [])
        var added = 0
        let source = "\(r.title) · \(r.id.uuidString.prefix(8))"
        for (voice, name) in names {
            guard let i = r.speakers.firstIndex(where: { $0.id == voice }) else { continue }
            let clean = name?.trimmingCharacters(in: .whitespacesAndNewlines)
            r.speakers[i].name = (clean?.isEmpty ?? true) ? nil : clean
            guard let n = r.speakers[i].name, !learned.contains(voice),
                  let fp = Identifier.fingerprint(of: r.speakers[i], source: source), fp.seconds >= 4 else { continue }
            profiles.add(fp, to: n)
            learned.insert(voice); added += 1
        }
        r.confirmedSpeakers = Array(learned).sorted()
        if added > 0 { try profiles.save() }
        return added
    }
}
