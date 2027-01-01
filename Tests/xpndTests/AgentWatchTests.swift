import Testing
@testable import xpnd

@Suite struct AgentWatchTests {
    private let start = ContinuousClock.now

    /// Runs one check per second: each entry is the screen's digest that second.
    private func run(_ watch: inout AgentWatch, _ digests: [Int], from second: Int = 0, typing: Bool = false, seen: Bool = false,
                     columns: Int = 80) -> [Bool] {
        digests.enumerated().map { offset, digest in
            watch.check(ScreenSnapshot(columns: columns, rows: 24, digest: digest), typing: typing, seen: seen,
                        now: start + .seconds(second + offset))
        }
    }

    @Test func aScreenThatKeepsChangingIsWorkingAndAStillOneNeedsYou() {
        var watch = AgentWatch(now: start)
        // The first screen is only a baseline; two changes in a row start the work.
        let r1 = run(&watch, [1, 2])
        #expect(r1 == [false, false])
        #expect(watch.state == .idle)
        let r2 = run(&watch, [3, 4, 5], from: 2)
        #expect(r2 == [false, false, false])
        #expect(watch.state == .working)
        // Still for less than `quiet`: it may only be thinking.
        let r3 = run(&watch, [5, 5, 5], from: 5)
        #expect(r3 == [false, false, false])
        #expect(watch.state == .working)
        // The last change was at second 4; four seconds on it's waiting, and says so once.
        let r4 = run(&watch, [5, 5, 5], from: 8)
        #expect(r4 == [true, false, false])
        #expect(watch.state == .needsYou)
        #expect(watch.since == start + .seconds(8))
    }

    @Test func soundsFollowStartingAndStopping() {
        #expect(AgentWatch.change(from: .idle, to: .working) == .started)
        #expect(AgentWatch.change(from: .needsYou, to: .working) == .started)
        #expect(AgentWatch.change(from: .working, to: .needsYou) == .stopped)
        #expect(AgentWatch.change(from: .working, to: .idle) == .stopped) // stopped in the tab being looked at
        #expect(AgentWatch.change(from: .working, to: .working) == nil)
        #expect(AgentWatch.change(from: .needsYou, to: .idle) == nil) // only seen
        #expect(AgentWatch.change(from: .working, to: nil) == nil) // quit, or the tab closed
        #expect(AgentWatch.change(from: nil, to: .idle) == nil)
    }

    @Test func oneRedrawIsNotWork() {
        var watch = AgentWatch(now: start)
        // A clock in a status line: one change, then still, again and again.
        let r5 = run(&watch, [1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 4, 4, 4])
        #expect(r5.allSatisfy { !$0 })
        #expect(watch.state == .idle)
    }

    @Test func typingIsNotWork() {
        var watch = AgentWatch(now: start)
        let r6 = run(&watch, [1, 2, 3, 4, 5, 6], typing: true)
        #expect(r6.allSatisfy { !$0 })
        #expect(watch.state == .idle)
    }

    @Test func typingIntoAWorkingAgentDoesNotEndItsWork() {
        var watch = AgentWatch(now: start)
        _ = run(&watch, [1, 2, 3])
        #expect(watch.state == .working)
        _ = run(&watch, [4, 5, 6, 7, 8, 9], from: 3, typing: true)
        #expect(watch.state == .working)
        // Then it goes quiet with no typing: four seconds after the last key.
        let r7 = run(&watch, [9, 9, 9, 9], from: 9)
        #expect(r7 == [false, false, false, true])
    }

    @Test func aResizeIsNotWork() {
        var watch = AgentWatch(now: start)
        _ = run(&watch, [1])
        // The window is dragged wider: new text every second, at a new size each time.
        for (second, columns) in [81, 82, 83, 84].enumerated() {
            let r8 = run(&watch, [second + 10], from: second + 1, columns: columns)
            #expect(!r8[0])
        }
        #expect(watch.state == .idle)
    }

    @Test func aTabBeingLookedAtNeverNeedsYou() {
        var watch = AgentWatch(now: start)
        let r9 = run(&watch, [1, 2, 3, 3, 3, 3, 3, 3], seen: true)
        #expect(r9.allSatisfy { !$0 })
        #expect(watch.state == .idle)
    }

    @Test func lookingAnswersNeedsYou() {
        var watch = AgentWatch(now: start)
        _ = run(&watch, [1, 2, 3, 3, 3, 3, 3])
        #expect(watch.state == .needsYou)
        let r10 = run(&watch, [3], from: 7, seen: true)
        #expect(r10 == [false])
        #expect(watch.state == .idle)
    }

    @Test func anUnreadableScreenIsNotAChange() {
        var watch = AgentWatch(now: start)
        _ = run(&watch, [1])
        for second in 1...4 {
            let began = watch.check(nil, typing: false, seen: false, now: start + .seconds(second))
            #expect(!began)
        }
        #expect(watch.state == .idle)
    }

    @Test func agentsByProgramAndByClaudesTitle() {
        #expect(AgentWatch.agent(program: "claude", title: nil, titleCounts: true) == "claude")
        #expect(AgentWatch.agent(program: "agy", title: nil, titleCounts: true) == "agy")
        #expect(AgentWatch.agent(program: "codex", title: nil, titleCounts: true) == "codex")
        #expect(AgentWatch.apps["agy"] == "com.google.antigravity")
        #expect(AgentWatch.agent(program: "vim", title: "notes.txt", titleCounts: true) == nil)
        // Over SSH the program is ssh (or unknown): Claude Code's title gives it away.
        #expect(AgentWatch.agent(program: "ssh", title: "◐ Fix the login", titleCounts: true) == "claude")
        #expect(AgentWatch.agent(program: nil, title: "✳ Claude Code", titleCounts: true) == "claude")
        // A shell back at its prompt with a dropped session's title still showing.
        #expect(AgentWatch.agent(program: nil, title: "✳ Claude Code", titleCounts: false) == nil)
        #expect(AgentWatch.agent(program: nil, title: "jesse@web: ~", titleCounts: true) == nil)
    }

    @Test func claudesTopicFromItsTitle() {
        // Captured from Claude Code 2.1.341.
        #expect(AgentWatch.claudeTopic("✳ Claude Code") == "Claude Code")
        #expect(AgentWatch.claudeTopic("◐ Slow counting from one to five") == "Slow counting from one to five")
        #expect(AgentWatch.claudeTopic("◑ Slow counting from one to five") == "Slow counting from one to five")
        #expect(AgentWatch.claudeTopic("Claude Code") == nil)
        #expect(AgentWatch.claudeTopic("✳") == nil)
        #expect(AgentWatch.claudeTopic("") == nil)
        #expect(AgentWatch.topic(title: "◐ Fix the login") == "Fix the login")
        #expect(AgentWatch.topic(title: "aider xpnd") == "aider xpnd")
        #expect(AgentWatch.topic(title: nil) == nil)
    }

    @Test func titlesAreCleaned() {
        #expect(AgentWatch.cleanTitle("  ✳ Fix it\u{07}\n") == "✳ Fix it")
        #expect(AgentWatch.cleanTitle("\u{1B}") == nil)
        #expect(AgentWatch.cleanTitle("") == nil)
        #expect(AgentWatch.cleanTitle(String(repeating: "a", count: 500))?.count == 120)
    }

    @Test func elapsedText() {
        #expect(AgentWatch.elapsedText(.seconds(0)) == "0s")
        #expect(AgentWatch.elapsedText(.milliseconds(59_900)) == "59s")
        #expect(AgentWatch.elapsedText(.seconds(60)) == "1m")
        #expect(AgentWatch.elapsedText(.seconds(3599)) == "59m")
        #expect(AgentWatch.elapsedText(.seconds(7300)) == "2h")
        #expect(AgentWatch.elapsedText(.seconds(-5)) == "0s")
    }
}
