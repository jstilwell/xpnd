import Foundation
import Testing
@testable import xpnd

struct TemplateTests {
    @Test func plainText() {
        #expect(Template.parse("hi") == [.text("hi")])
    }

    @Test func simpleVariable() {
        #expect(Template.parse("a#{date}b") == [
            .text("a"), .variable(name: "date", argument: nil, raw: "#{date}"), .text("b"),
        ])
    }

    @Test func argumentKeepsColons() {
        #expect(Template.parse("#{dateTime:HH:mm}") == [
            .variable(name: "dateTime", argument: "HH:mm", raw: "#{dateTime:HH:mm}"),
        ])
    }

    @Test func escapesInArgument() {
        let src = #"#{input:a\}b\\c}"#
        #expect(Template.parse(src) == [.variable(name: "input", argument: #"a}b\c"#, raw: src)])
    }

    @Test func unterminatedIsText() {
        #expect(Template.parse("x#{date") == [.text("x#{date")])
        #expect(Template.parse(#"#{input:a\}"#) == [.text(#"#{input:a\}"#)])
    }

    /// Each unclosed `#{x:` used to rescan to the end: 50,000 of them took minutes on the main thread.
    @Test func manyUnclosedArgumentsParseInLinearTime() {
        let src = String(repeating: "#{a:", count: 50_000)
        let start = ContinuousClock.now
        #expect(Template.parse(src) == [.text(src)])
        #expect(ContinuousClock.now - start < .seconds(30)) // far from the ~0.1 s it takes; quadratic is minutes
    }

    @Test func variablesBeforeAnUnclosedArgumentStillParse() {
        #expect(Template.parse(#"#{date} #{input:a\} #{a:"#) == [
            .variable(name: "date", argument: nil, raw: "#{date}"), .text(#" #{input:a\} #{a:"#),
        ])
        #expect(Template.parse("#{a:x #{date}") == [.variable(name: "a", argument: "x #{date", raw: "#{a:x #{date}")])
    }

    @Test func spaceInBracesIsText() {
        #expect(Template.parse("#{ date }") == [.text("#{ date }")])
    }

    @Test func adjacentTextMerges() {
        #expect(Template.parse("a#{ x }b") == [.text("a#{ x }b")])
    }

    @Test func backslashOutsideArgumentIsLiteral() {
        #expect(Template.parse(##"\#{date}\"##) == [
            .text(##"\"##), .variable(name: "date", argument: nil, raw: "#{date}"), .text(##"\"##),
        ])
    }

    @Test func emptyArgumentAndOtherBackslash() {
        #expect(Template.parse("#{input:}") == [.variable(name: "input", argument: "", raw: "#{input:}")])
        #expect(Template.parse(#"#{input:a\nb}"#) == [
            .variable(name: "input", argument: #"a\nb"#, raw: #"#{input:a\nb}"#),
        ])
    }

    @Test func rangesAreUTF16() {
        let marks = Template.parseWithRanges("👍🏽 #{date} x")
        #expect(marks.count == 3)
        #expect(marks[1].range == NSRange(location: 5, length: 7))
        #expect(marks[1].token == .variable(name: "date", argument: nil, raw: "#{date}"))
        #expect(marks[2].range == NSRange(location: 12, length: 2))
    }
}
