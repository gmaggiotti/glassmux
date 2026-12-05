import Foundation

/// Addressing an agent by voice: "socket-api, run the tests" goes to
/// `socket-api` with the text "run the tests".
///
/// Speech doesn't render names the way they're typed, so names compare
/// loosely: case, spaces, hyphens and underscores don't matter ("Socket API"
/// is `socket-api`), spelled numbers are digits ("agent one" is `agent-1`),
/// and "dash"/"hyphen" said out loud are dropped. The name must be followed
/// by a comma (or other break) or be all that was said, so "fix the bug"
/// isn't sent to an agent named `fix`. Engines turn a pause after the first
/// words into a comma (`withPauses`).
public enum VoiceAddress {
    public struct Resolved: Equatable, Sendable {
        public var agent: String
        public var text: String
    }

    /// Who a transcript addresses, and what's left to send; nil when it
    /// doesn't start with exactly one agent's name.
    public static func resolve(_ transcript: String, agents: [String]) -> Resolved? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let head: Substring
        let rest: Substring
        if let cut = trimmed.firstIndex(where: { breaks.contains($0) }) {
            head = trimmed[..<cut]
            rest = trimmed[trimmed.index(after: cut)...]
        } else {
            head = trimmed[...]
            rest = ""
        }
        let spoken = key(head)
        guard !spoken.isEmpty else { return nil }
        let hits = agents.filter { key($0[...]) == spoken }
        guard hits.count == 1 else { return nil }
        return Resolved(agent: hits[0], text: rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Words with their timing, as a recognizer reports them.
    public struct TimedWord: Equatable, Sendable {
        public var text: String
        public var start: TimeInterval
        public var duration: TimeInterval

        public init(_ text: String, start: TimeInterval, duration: TimeInterval) {
            self.text = text
            self.start = start
            self.duration = duration
        }
    }

    /// The words joined with spaces, and a comma after the first pause
    /// among the opening words: how "socket api ⏸ run the tests" becomes
    /// addressable.
    public static func withPauses(
        _ words: [TimedWord], minPause: TimeInterval = 0.35, withinFirst: Int = 4
    ) -> String {
        var out: [String] = []
        var marked = false
        for (i, word) in words.enumerated() {
            var text = word.text
            if !marked, i < withinFirst, i + 1 < words.count,
                words[i + 1].start - (word.start + word.duration) >= minPause
            {
                marked = true
                if let last = text.last, !breaks.contains(last) { text += "," }
            }
            out.append(text)
        }
        return out.joined(separator: " ")
    }

    /// The transcript to use: the recognizer's punctuated text, unless only
    /// the pause-marked version addresses an agent ("socket api ⏸ run …"
    /// punctuated without a comma).
    public static func bestTranscript(formatted: String, words: [TimedWord], agents: [String]) -> String {
        guard resolve(formatted, agents: agents) == nil else { return formatted }
        let paused = withPauses(words)
        return resolve(paused, agents: agents) == nil ? formatted : paused
    }

    private static let breaks: Set<Character> = [",", ":", ";", ".", "!", "?", "—"]

    private static let numbers: [String: String] = [
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6",
        "seven": "7", "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12",
        "thirteen": "13", "fourteen": "14", "fifteen": "15", "sixteen": "16", "seventeen": "17",
        "eighteen": "18", "nineteen": "19", "twenty": "20",
    ]

    private static let dropped: Set<String> = ["dash", "hyphen", "underscore"]

    /// A name's comparable form: lowercase letters and digits only.
    static func key(_ name: Substring) -> String {
        name.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !dropped.contains($0) }
            .map { numbers[$0] ?? $0 }
            .joined()
    }

    /// How a name might be said, for the recognizer's vocabulary:
    /// "socket-api" also as "socket api".
    public static func spokenForms(of names: [String]) -> [String] {
        var out: [String] = []
        for name in names {
            out.append(name)
            let spaced = name.split { $0 == "-" || $0 == "_" || $0 == "." }.joined(separator: " ")
            if spaced != name { out.append(spaced) }
        }
        return out
    }
}
