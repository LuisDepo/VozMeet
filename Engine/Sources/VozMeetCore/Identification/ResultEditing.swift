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
