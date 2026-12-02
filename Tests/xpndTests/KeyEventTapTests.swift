import AppKit
import Carbon.HIToolbox
import Testing
@testable import xpnd

/// The tap's own filtering: xpnd's posted keys are skipped, and a tap macOS switched off starts the word over.
@MainActor struct KeyEventTapTests {
    @MainActor final class Heard {
        var keys: [KeyInput] = []
        var clicks: [Bool] = []
    }

    private func tap(_ heard: Heard) -> KeyEventTap {
        _ = NSApplication.shared // the tap asks NSApp whether xpnd is active
        return KeyEventTap(onKey: { key, _ in heard.keys.append(key) }, onMouseDown: { heard.clicks.append($0) })
    }

    private func key(marked: Bool) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_A), keyDown: true))
        if marked { event.setIntegerValueField(.eventSourceUserData, value: SyntheticEvent.marker) }
        return event
    }

    /// Otherwise xpnd's own backspaces and pastes would read as typing and cancel or retrigger expansions.
    @Test func skipsXpndsOwnKeys() throws {
        let heard = Heard()
        tap(heard).received(.keyDown, try key(marked: true))
        #expect(heard.keys.isEmpty)
    }

    @Test func hearsOtherKeys() throws {
        let heard = Heard()
        tap(heard).received(.keyDown, try key(marked: false))
        #expect(heard.keys.count == 1)
    }

    /// Keys went unheard while macOS had the tap off, so a keyword can't span the gap.
    @Test func aDisabledTapResetsTheWord() throws {
        let heard = Heard()
        let tap = tap(heard)
        tap.received(.tapDisabledByTimeout, try key(marked: false))
        tap.received(.tapDisabledByUserInput, try key(marked: false))
        #expect(heard.keys == [.reset, .reset])
    }

    @Test func clicksAreReported() throws {
        let heard = Heard()
        let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        tap(heard).received(.leftMouseDown, click)
        #expect(heard.clicks.count == 1)
        #expect(heard.keys.isEmpty)
    }
}
