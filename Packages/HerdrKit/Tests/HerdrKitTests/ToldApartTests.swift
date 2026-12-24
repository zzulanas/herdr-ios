import Testing
@testable import HerdrKit

@Suite struct ToldApartTests {
    private func space(_ id: String, _ name: String, _ folder: String, _ tabs: String...) -> Names.ListedSpace {
        .init(id: id, name: name, folder: folder, tabs: tabs)
    }

    @Test func aNameOrFolderOfItsOwnNeedsNothing() {
        #expect(Names.toldApart([space("a", "webapp", "~/webapp", "x"), space("b", "webapp", "~/old/webapp", "x"), space("c", "~", "~", "x")]).isEmpty)
    }

    @Test func theSameNameAndFolderShowTheirTabs() {
        #expect(Names.toldApart([space("a", "webapp", "~/webapp", "Search", "Logs"), space("b", "webapp", "~/webapp", "Checkout")])
                == ["a": "Search, Logs", "b": "Checkout"])
    }

    @Test func withTheSameTabsOrNoneTheyAreNumberedInOrder() {
        #expect(Names.toldApart([space("a", "~", "~", "bash"), space("x", "docs", "~/docs"), space("b", "~", "~", "bash")]) == ["a": "1 of 2", "b": "2 of 2"])
        #expect(Names.toldApart([space("a", "~", "~"), space("b", "~", "~", "bash")]) == ["a": "1 of 2", "b": "2 of 2"])
    }
}
