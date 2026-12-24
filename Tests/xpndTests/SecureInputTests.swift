import Carbon.HIToolbox
import Testing
@testable import xpnd

/// macOS counts secure input for the whole Mac: one enable too many leaves every app's shortcuts and keywords dead.
@MainActor struct SecureInputTests {
    @MainActor final class Mac {
        var calls: [Bool] = []
        var answer = OSStatus(noErr)
    }

    private func input(_ mac: Mac) -> SecureInput {
        SecureInput { mac.calls.append($0); return mac.answer }
    }

    @Test func everyEnableGetsOneDisable() {
        let mac = Mac()
        let input = input(mac)
        for wanted in [false, true, true, false, false, true, false] { input.update(wanted: wanted) }
        #expect(mac.calls == [true, false, true, false])
        #expect(!input.isOn)
    }

    @Test func aRefusedCallIsTriedAgain() {
        let mac = Mac()
        let input = input(mac)
        mac.answer = OSStatus(paramErr)
        input.update(wanted: true)
        #expect(!input.isOn)
        mac.answer = OSStatus(noErr)
        input.update(wanted: true)
        #expect(input.isOn)
        #expect(mac.calls == [true, true])
    }
}
