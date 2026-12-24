import Carbon.HIToolbox

/// Keeps other apps from seeing a password typed at a prompt in a built-in tab (macOS's secure keyboard input). It holds
/// for the whole Mac and is counted, so it's on only while that tab has the keyboard, and each enable gets one disable.
@MainActor final class SecureInput {
    private(set) var isOn = false
    private let set: (Bool) -> OSStatus

    init(set: @escaping (Bool) -> OSStatus = { $0 ? EnableSecureEventInput() : DisableSecureEventInput() }) {
        self.set = set
    }

    func update(wanted: Bool) {
        guard wanted != isOn, set(wanted) == noErr else { return }
        isOn = wanted
    }
}
