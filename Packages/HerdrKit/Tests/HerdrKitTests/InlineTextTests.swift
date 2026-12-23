import Foundation
import Testing
@testable import HerdrKit

@Suite struct InlineTextTests {
    private func inline(_ s: String) throws -> AttributedString {
        try AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    }

    @Test func manyChangesOfStyleAreCapped() throws {
        let text = try inline(String(repeating: "*a* ", count: 1000))      // as long as a card's text can be
        #expect(text.runs.count > 1000)
        let capped = InlineText.capped(text)
        #expect(capped.runs.count <= InlineText.mostRuns)
        #expect(String(capped.characters) == String(text.characters), "words were lost")
        #expect(capped.runs.first?.inlinePresentationIntent == .emphasized)
        #expect(capped.runs.reversed().first?.inlinePresentationIntent == nil)
    }

    @Test func ordinaryTextStaysAsItIs() throws {
        for s in ["", "plain", "**Check:** the total in `cart.ts`, see [the draft](https://example.com)"] {
            let text = try inline(s)
            #expect(InlineText.capped(text) == text)
        }
        let text = try inline("*a* b *c*")
        #expect(InlineText.capped(text, to: 3) == text)
        #expect(InlineText.capped(text, to: 2).runs.count == 2)
    }
}
