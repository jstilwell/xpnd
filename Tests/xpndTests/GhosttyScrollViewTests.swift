import AppKit
import Testing
@testable import xpnd

struct GhosttyScrollViewTests {
    private let bar = GhosttySurfaceView.Scrollbar(total: 1000, offset: 500, len: 40)

    @Test func knobMapsToTopRow() {
        #expect(GhosttyScrollView.row(for: .knob, value: 0, bar: bar) == 0)
        #expect(GhosttyScrollView.row(for: .knob, value: 1, bar: bar) == 960)
        #expect(GhosttyScrollView.row(for: .knobSlot, value: 0.5, bar: bar) == 480)
        #expect(GhosttyScrollView.row(for: .knob, value: 1.5, bar: bar) == 960)
    }

    @Test func pagesStopAtTheEnds() {
        #expect(GhosttyScrollView.row(for: .decrementPage, value: 0, bar: bar) == 460)
        #expect(GhosttyScrollView.row(for: .incrementPage, value: 0, bar: bar) == 540)
        let top = GhosttySurfaceView.Scrollbar(total: 1000, offset: 10, len: 40)
        #expect(GhosttyScrollView.row(for: .decrementPage, value: 0, bar: top) == 0)
        let bottom = GhosttySurfaceView.Scrollbar(total: 1000, offset: 950, len: 40)
        #expect(GhosttyScrollView.row(for: .incrementPage, value: 0, bar: bottom) == 960)
    }

    @Test func nothingToScroll() {
        let full = GhosttySurfaceView.Scrollbar(total: 40, offset: 0, len: 40)
        #expect(GhosttyScrollView.row(for: .knob, value: 0.5, bar: full) == nil)
        #expect(GhosttyScrollView.row(for: .noPart, value: 0.5, bar: bar) == nil)
    }

    @Test func copiedTextCountsCharacters() {
        #expect(GhosttyScrollView.copiedText(1) == "Copied 1 character")
        #expect(GhosttyScrollView.copiedText(42) == "Copied 42 characters")
        #expect(GhosttyScrollView.copiedText(1234) == "Copied \(1234.formatted()) characters")
    }
}
