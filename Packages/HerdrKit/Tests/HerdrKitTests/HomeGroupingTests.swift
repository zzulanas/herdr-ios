import Testing
@testable import HerdrKit

@Suite struct HomeGroupingTests {
    typealias Agent = HomeGrouping.Agent

    /// One line per section: "blocked 2: a >b c(a)": count, then rows; ">" nested, "(a)" its named parent.
    private func layout(_ agents: Agent...) -> [String] {
        HomeGrouping.sections(agents).map { s in
            "\(s.attention) \(s.count): " + s.rows.map { ($0.nested ? ">" : "") + $0.id + ($0.parent.map { "(\($0))" } ?? "") }.joined(separator: " ")
        }
    }

    @Test func sectionsInOrderKeepingRowOrder() {
        #expect(layout(Agent(id: "i", attention: .idle), Agent(id: "w2", attention: .working), Agent(id: "d", attention: .done),
                       Agent(id: "b", attention: .blocked), Agent(id: "w1", attention: .working), Agent(id: "n", attention: .none))
                == ["blocked 1: b", "working 2: w2 w1", "done 1: d", "idle 2: i n"])
        #expect(HomeGrouping.sections([]).isEmpty)
    }

    @Test func waitingSubAgentIsUnderNeedsYouWhateverItsParentDoes() {
        for (parent, rest) in [(Attention.idle, "idle 1: p"), (.done, "done 1: p"), (.working, "working 1: p")] {
            #expect(layout(Agent(id: "p", attention: parent), Agent(id: "c", parent: "p", attention: .blocked))
                    == ["blocked 1: c(p)", rest])
        }
        #expect(layout(Agent(id: "p", attention: .blocked), Agent(id: "c", parent: "p", attention: .blocked))
                == ["blocked 2: p >c"])
    }

    @Test func workingSubAgentOfAQuietParentIsUnderWorking() {
        #expect(layout(Agent(id: "p", attention: .idle), Agent(id: "c", parent: "p", attention: .working))
                == ["working 1: c(p)", "idle 1: p"])
        #expect(layout(Agent(id: "p", attention: .done), Agent(id: "c", parent: "p", attention: .working))
                == ["working 1: c(p)", "done 1: p"])
    }

    @Test func lessOrEquallyUrgentSubAgentsStayNestedAndUncounted() {
        #expect(layout(Agent(id: "p", attention: .blocked), Agent(id: "w", parent: "p", attention: .working), Agent(id: "i", parent: "p", attention: .idle))
                .first == "blocked 1: p >w >i")
        #expect(layout(Agent(id: "p", attention: .working), Agent(id: "w", parent: "p", attention: .working), Agent(id: "d", parent: "p", attention: .done))
                == ["working 2: p >w >d"])
    }

    @Test func finishedSubAgentStaysUnderItsIdleParent() {
        #expect(layout(Agent(id: "p", attention: .idle), Agent(id: "c", parent: "p", attention: .done)) == ["idle 1: p >c"])
        #expect(layout(Agent(id: "p", attention: .done), Agent(id: "c", parent: "p", attention: .idle)) == ["done 1: p >c"])
    }

    /// Everyone finishes, then the parent is opened: that marks only the parent
    /// seen, and must not scatter its sub-agents.
    @Test func openingAFinishedParentKeepsTheFamilyTogether() {
        let family = ["p", "c1", "c2", "c3"]
        var tracker = AttentionTracker()
        func home() -> [String] {
            let a = family.map { Agent(id: $0, parent: $0 == "p" ? nil : "p", attention: tracker.display($0)) }
            return layout(a[0], a[1], a[2], a[3])
        }
        for word in ["working", "idle"] { for f in family { tracker.setWord(f, word, looking: false) } }
        #expect(home() == ["done 4: p >c1 >c2 >c3"])
        tracker.markSeen(["p"])
        #expect(home() == ["idle 1: p >c1 >c2 >c3"])
    }

    @Test func grandchildrenAreListed() {
        #expect(layout(Agent(id: "p", attention: .working), Agent(id: "c", parent: "p", attention: .working), Agent(id: "g", parent: "c", attention: .idle),
                       Agent(id: "c2", parent: "p", attention: .idle)) == ["working 2: p >c >g >c2"])
        // Their own row when more urgent; a family moves with its head.
        #expect(layout(Agent(id: "p", attention: .idle), Agent(id: "c", parent: "p", attention: .working), Agent(id: "g", parent: "c", attention: .blocked),
                       Agent(id: "g2", parent: "c", attention: .idle)) == ["blocked 1: g(c)", "working 1: c(p) >g2", "idle 1: p"])
    }

    @Test func unlistedParentMeansNoNesting() {
        #expect(layout(Agent(id: "c", parent: "gone", attention: .idle)) == ["idle 1: c"])
    }

    @Test func parentLoopsListEveryoneOnce() {
        #expect(layout(Agent(id: "s", parent: "s", attention: .working)) == ["working 1: s"])
        #expect(layout(Agent(id: "a", parent: "b", attention: .idle), Agent(id: "b", parent: "a", attention: .idle)) == ["idle 2: a >b"])
        #expect(layout(Agent(id: "a", parent: "b", attention: .idle), Agent(id: "b", parent: "a", attention: .blocked)) == ["blocked 1: b(a)", "idle 1: a"])
    }
}
