import Foundation

/// Agent replies made for the ear: Markdown, code and drawn views left out, so a reply can be read aloud.
public enum SpokenText {
    /// `codeNote` replaces each code block (e.g. "Code is on the screen."), said once even for several blocks.
    public static func from(_ markdown: String, codeNote: String, limit: Int = 1200) -> String {
        var lines: [String] = []
        var inFence = false
        var saidCode = false
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                if !inFence && !saidCode { lines.append(codeNote); saidCode = true }
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if line.hasPrefix("|") { continue }                                  // tables don't read well
            if line.allSatisfy({ "-*_= ".contains($0) }) { continue }            // rules
            var t = line
            t = t.replacing(/^#{1,6}\s+/, with: "")                              // headings
            t = t.replacing(/^(?:[-*+]|\d+[.)])\s+/, with: "")                   // list markers
            t = t.replacing(/^>\s?/, with: "")                                   // quotes
            t = t.replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.output.1) }   // links and images → their text
            t = t.replacing(/https?:\/\/\S+/, with: "")                          // bare URLs
            t = t.replacing(/`([^`]*)`/) { String($0.output.1) }                // inline code
            t = t.replacing(/(\*\*|__|\*|_|~~)(\S(?:.*?\S)?)\1/) { String($0.output.2) }   // emphasis
            t = t.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { lines.append(t) }
        }
        var out = lines.joined(separator: "\n")
        if out.count > limit {
            // End at a sentence inside the limit when there is one.
            let cut = String(out.prefix(limit))
            if let end = cut.lastIndex(where: { ".!?".contains($0) }), cut.distance(from: cut.startIndex, to: end) > limit / 2 {
                out = String(cut[...end])
            } else {
                out = cut + "…"
            }
        }
        return out
    }
}

/// What the user can say while hands-free.
public enum VoiceCommand: Sendable, Equatable {
    case allow, deny, stop

    /// The command in a short transcript, in English or German; nil for anything else (so a longer sentence that
    /// happens to contain "stop" isn't taken as one).
    public static func parse(_ transcript: String) -> VoiceCommand? {
        let words = transcript.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
        guard !words.isEmpty, words.count <= 4 else { return nil }
        let set = Set(words)
        if !set.isDisjoint(with: ["stop", "stopp", "stoppen", "cancel", "abbrechen", "halt"]) { return .stop }
        if !set.isDisjoint(with: ["deny", "no", "nope", "nein", "ablehnen", "reject"]) { return .deny }
        if !set.isDisjoint(with: ["allow", "yes", "yeah", "approve", "okay", "ok", "ja", "erlauben", "zulassen", "go"]) { return .allow }
        return nil
    }
}
