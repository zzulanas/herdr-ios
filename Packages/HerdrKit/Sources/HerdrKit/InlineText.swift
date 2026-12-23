import Foundation

/// Limits for inline Markdown that is drawn as one `Text` inside another per change of style.
public enum InlineText {
    /// `Text`s nest that deep, and very deep ones could overflow the stack.
    public static let mostRuns = 200

    /// The same words with at most `most` (2 or more) runs: what comes after the limit is plain.
    public static func capped(_ s: AttributedString, to most: Int = mostRuns) -> AttributedString {
        guard s.runs.count > most, let last = s.runs.prefix(most - 1).last else { return s }
        let cut = last.range.upperBound
        var out = AttributedString(s[s.startIndex..<cut])
        out.append(AttributedString(String(s.characters[cut..<s.endIndex])))
        return out
    }
}
