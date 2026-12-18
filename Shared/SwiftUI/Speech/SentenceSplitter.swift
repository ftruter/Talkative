import Foundation

/// Cuts text that arrives in pieces into sentences, so each can be spoken as soon as it is
/// complete instead of waiting for the whole reply.
struct SentenceSplitter {
    private var pending = ""

    /// Marks that end a sentence when white space follows.
    private static let terminators: Set<Character> = [".", "!", "?", "…"]
    /// Marks that end a sentence on their own, in languages written without spaces.
    private static let wideTerminators: Set<Character> = ["。", "！", "？"]
    /// Quotes and brackets that may close a sentence after its final mark.
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "»"]
    /// Words whose full stop rarely ends a sentence.
    private static let abbreviations: Set<String> = ["mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "vs", "e.g", "i.e"]

    /// Adds a piece of text and returns the sentences it completes.
    mutating func append(_ text: String) -> [String] {
        pending += text
        var sentences: [String] = []
        while let end = boundary() {
            let sentence = String(pending[..<end])
            pending = String(pending[end...])
            if let speakable = Self.speakable(sentence) { sentences.append(speakable) }
        }
        return sentences
    }

    /// Whatever is left when the text ends without a final mark.
    mutating func finish() -> String? {
        defer { pending = "" }
        return Self.speakable(pending)
    }

    /// Where the first complete sentence in `pending` ends, if it holds one.
    private func boundary() -> String.Index? {
        var index = pending.startIndex
        while index < pending.endIndex {
            let character = pending[index]
            let next = pending.index(after: index)
            if character.isNewline || Self.wideTerminators.contains(character) { return next }
            if Self.terminators.contains(character) {
                var end = next
                while end < pending.endIndex,
                      Self.terminators.contains(pending[end]) || Self.closers.contains(pending[end]) {
                    end = pending.index(after: end)
                }
                // At the end of what has arrived, "3." may yet become "3.5": wait for more.
                if end < pending.endIndex, pending[end].isWhitespace,
                   !(character == "." && endsWithAbbreviation(pending[..<index])) {
                    return end
                }
            }
            index = next
        }
        return nil
    }

    /// Whether the last word is an initial ("J.") or a title such as "Dr".
    private func endsWithAbbreviation(_ text: Substring) -> Bool {
        let word = text.split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
        return Self.abbreviations.contains(word) || (word.count == 1 && word.first?.isLetter == true)
    }

    /// The sentence without surrounding space, or nil if there is nothing in it to say.
    private static func speakable(_ sentence: String) -> String? {
        let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains { $0.isLetter || $0.isNumber } ? trimmed : nil
    }
}
