import AppKit
import Carbon.HIToolbox
import GhosttyKit

/// A libghostty surface: the view its Metal renderer draws into, and the keyboard, input-method and mouse events
/// it turns into libghostty calls. A trimmed adaptation of Ghostty's SurfaceView_AppKit.swift (MIT, see
/// "Ghostty License.txt"): no splits, search, inspector, drag and drop, QuickLook or services.
@MainActor final class GhosttySurfaceView: NSView, @preconcurrency NSTextInputClient, NSMenuItemValidation {
    private(set) var surface: ghostty_surface_t?
    /// The process ended (libghostty's child-exited action).
    var onChildExited: (() -> Void)?
    /// libghostty's scrollbar: `total` rows of scrollback and screen, `len` of them shown from row `offset` down.
    struct Scrollbar: Equatable, Sendable { var total, offset, len: UInt64 }
    var onScrollbar: ((Scrollbar) -> Void)?
    /// Text went from this terminal to the clipboard: how many characters, never the text.
    var onCopy: ((Int) -> Void)?
    /// A ⌘V with no text on the clipboard: true when it took the clipboard's image. Unset, such a paste pastes nothing.
    var onPasteImage: ((NSPasteboard) -> Bool)?
    /// The title the program set (OSC 0/2), cleaned (`AgentWatch.cleanTitle`); nil for none.
    var title: String?
    /// When a key was last pressed here: the time only, never the key.
    private(set) var lastKeyDown: ContinuousClock.Instant?
    /// When the terminal was last clicked: the time only.
    private(set) var lastMouseDown: ContinuousClock.Instant?
    private var pointer: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }
    private var markedText = NSMutableAttributedString()
    /// Non-nil while `keyDown` runs `interpretKeyEvents`: text the input method committed for this key.
    private var keyTextAccumulator: [String]?
    /// See Ghostty's notes on `lastPerformKeyEvent`: a ⌘ or ⌃ key AppKit sends back through `doCommand`.
    private var lastPerformKeyEvent: TimeInterval?
    private var cursorShape = NSCursor.iBeam
    private var focused = false { didSet { GhosttyRuntime.shared.updateSecureInput() } }
    /// The program here is reading a password: the terminal's echo is off for a line of input.
    var readsPassword = false { didSet { GhosttyRuntime.shared.updateSecureInput() } }
    var wantsSecureInput: Bool { readsPassword && focused && window?.isKeyWindow == true && NSApp.isActive }

    /// `command`: nil runs the user's login shell (libghostty's default). `environment`: variables for the surface's
    /// process on top of the app's own.
    init?(runtime: GhosttyRuntime, command: String?, workingDirectory: String? = nil, environment: [String: String]) {
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        // A change made while no tab was on screen reached no surface's `apply`, so the shared config may be behind.
        runtime.apply(AppSettings.shared.builtInTerminal)
        guard let app = runtime.app else { return nil }
        runtime.register(self, at: pointer)
        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: pointer))
        config.userdata = pointer
        config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        config.context = GHOSTTY_SURFACE_CONTEXT_TAB
        let pairs = Array(environment)
        let texts: [String] = pairs.flatMap { [$0.key, $0.value] }
        let strings = texts.map { strdup($0) }
        let command = command.flatMap { strdup($0) }, directory = workingDirectory.flatMap { strdup($0) }
        defer { (strings + [command, directory]).forEach { free($0) } }
        var vars = pairs.indices.map {
            ghostty_env_var_s(key: UnsafePointer(strings[2 * $0]), value: UnsafePointer(strings[2 * $0 + 1]))
        }
        config.command = UnsafePointer(command)
        config.working_directory = UnsafePointer(directory)
        surface = vars.withUnsafeMutableBufferPointer { buffer in
            config.env_vars = buffer.baseAddress
            config.env_var_count = buffer.count
            return ghostty_surface_new(app, &config)
        }
        guard let surface else {
            runtime.unregister(pointer)
            return nil
        }
        runtime.setColorScheme(surface)
        updateTrackingAreas()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Ends the process (if it still runs) and frees the surface. Idempotent.
    func close() {
        guard let surface else { return }
        self.surface = nil
        GhosttyRuntime.shared.unregister(pointer)
        ghostty_surface_free(surface)
    }

    func childExited() {
        readsPassword = false
        onChildExited?()
    }

    func setMouseShape(_ shape: ghostty_action_mouse_shape_e) {
        cursorShape = switch shape {
        case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
        case GHOSTTY_MOUSE_SHAPE_DEFAULT: .arrow
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_GRAB: .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: .closedHand
        default: .iBeam
        }
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: cursorShape) }

    // MARK: Size, scale, focus

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { setFocus(true) }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { setFocus(false) }
        return result
    }

    private func setFocus(_ on: Bool) {
        focused = on
        if let surface { ghostty_surface_set_focus(surface, on) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateScale()
        if let surface { ghostty_surface_set_occlusion(surface, window != nil) } // a tab that isn't shown isn't drawn
        if let surface, let id = window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 {
            ghostty_surface_set_display_id(surface, id)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    private func updateScale() {
        guard let window else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()
        if let surface { ghostty_surface_set_content_scale(surface, window.backingScaleFactor, window.backingScaleFactor) }
        updateSize()
    }

    private func updateSize() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        let backing = convertToBacking(bounds.size)
        ghostty_surface_set_size(surface, UInt32(backing.width), UInt32(backing.height))
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        lastKeyDown = .now
        guard let surface else { return interpretKeyEvents([event]) }
        // Option-as-Alt and friends: the modifiers that should make the character.
        let translated = Self.flags(ghostty_surface_key_translation_mods(surface, Self.mods(event.modifierFlags)))
        var translationMods = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if translated.contains(flag) { translationMods.insert(flag) } else { translationMods.remove(flag) }
        }
        // The same event object when nothing changed: Korean input needs it.
        let translationEvent = translationMods == event.modifierFlags ? event : NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: translationMods,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: event.characters(byApplyingModifiers: translationMods) ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }
        let markedBefore = markedText.length > 0
        let layoutBefore = markedBefore ? nil : Self.keyboardLayoutID
        lastPerformKeyEvent = nil
        interpretKeyEvents([translationEvent])
        // The key switched the input source: it was the input method's.
        if !markedBefore && layoutBefore != Self.keyboardLayoutID { return }
        syncPreedit(clearIfNeeded: markedBefore)
        let composing = markedText.length > 0 || markedBefore
        if let list = keyTextAccumulator, !list.isEmpty {
            for text in list where !Self.isComposingControl(text, composing: composing) {
                if markedBefore {
                    _ = sendCommitted(action, text: text)
                } else {
                    _ = keyAction(action, event: event, translationEvent: translationEvent, text: text)
                }
            }
        } else if !Self.isComposingControl(event.characters, composing: composing) {
            _ = keyAction(action, event: event, translationEvent: translationEvent,
                          text: Self.ghosttyCharacters(translationEvent), composing: composing)
        }
    }

    override func keyUp(with event: NSEvent) {
        _ = keyAction(GHOSTTY_ACTION_RELEASE, event: event)
    }

    override func flagsChanged(with event: NSEvent) {
        let mod: UInt32
        switch Int(event.keyCode) {
        case kVK_CapsLock: mod = GHOSTTY_MODS_CAPS.rawValue
        case kVK_Shift, kVK_RightShift: mod = GHOSTTY_MODS_SHIFT.rawValue
        case kVK_Control, kVK_RightControl: mod = GHOSTTY_MODS_CTRL.rawValue
        case kVK_Option, kVK_RightOption: mod = GHOSTTY_MODS_ALT.rawValue
        case kVK_Command, kVK_RightCommand: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }
        if hasMarkedText() { return }
        var action = GHOSTTY_ACTION_RELEASE
        if Self.mods(event.modifierFlags).rawValue & mod != 0 {
            // Pressed, unless it's the other side's key that went up while this side is still held.
            let raw = event.modifierFlags.rawValue
            let sidePressed = switch Int(event.keyCode) {
            case kVK_RightShift: raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case kVK_RightControl: raw & UInt(NX_DEVICERCTLKEYMASK) != 0
            case kVK_RightOption: raw & UInt(NX_DEVICERALTKEYMASK) != 0
            case kVK_RightCommand: raw & UInt(NX_DEVICERCMDKEYMASK) != 0
            default: true
            }
            if sidePressed { action = GHOSTTY_ACTION_PRESS }
        }
        _ = keyAction(action, event: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, focused, let surface else { return false }
        // One of the few Ghostty bindings xpnd keeps (copy, paste, font size...).
        var key = Self.keyEvent(event, GHOSTTY_ACTION_PRESS)
        var flags = ghostty_binding_flags_e(0)
        let isBinding = (event.characters ?? "").withCString { pointer in
            key.text = pointer
            return ghostty_surface_key_is_binding(surface, key, &flags)
        }
        if isBinding {
            keyDown(with: event)
            return true
        }
        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            guard event.modifierFlags.contains(.control) else { return false }
            equivalent = "\r"
        case "/":
            // ⌃/ is ⌃_ (and doesn't beep).
            guard event.modifierFlags.contains(.control),
                  event.modifierFlags.isDisjoint(with: [.shift, .command, .option]) else { return false }
            equivalent = "_"
        default:
            if event.timestamp == 0 { return false }
            guard event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) else {
                lastPerformKeyEvent = nil
                return false
            }
            if let last = lastPerformKeyEvent, last == event.timestamp {
                lastPerformKeyEvent = nil
                equivalent = event.characters ?? ""
            } else {
                lastPerformKeyEvent = event.timestamp
                return false
            }
        }
        guard let final = NSEvent.keyEvent(
            with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil, characters: equivalent,
            charactersIgnoringModifiers: equivalent, isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
        keyDown(with: final)
        return true
    }

    override func doCommand(by selector: Selector) {
        if let last = lastPerformKeyEvent, let current = NSApp.currentEvent, last == current.timestamp {
            NSApp.sendEvent(current)
        }
    }

    private func keyAction(_ action: ghostty_input_action_e, event: NSEvent, translationEvent: NSEvent? = nil,
                           text: String? = nil, composing: Bool = false) -> Bool {
        guard let surface else { return false }
        var key = Self.keyEvent(event, action, translationMods: translationEvent?.modifierFlags)
        key.composing = composing
        // Control characters are Ghostty's to encode.
        guard let text, let first = text.utf8.first, first >= 0x20, first != 0x7F else { return ghostty_surface_key(surface, key) }
        return text.withCString { pointer in
            key.text = pointer
            return ghostty_surface_key(surface, key)
        }
    }

    /// Text as a paste: bracketed when the program asked for it, so an agent can tell a pasted path from typing.
    func paste(_ text: String) {
        guard let surface else { return }
        text.withCString { ghostty_surface_text(surface, $0, UInt(strlen($0))) }
    }

    /// Text as typed (an input method's commit, or a password at a prompt), never as a paste.
    @discardableResult
    func sendCommitted(_ action: ghostty_input_action_e = GHOSTTY_ACTION_PRESS, text: String) -> Bool {
        guard let surface else { return false }
        var key = ghostty_input_key_s()
        key.action = action
        key.mods = GHOSTTY_MODS_NONE
        key.consumed_mods = GHOSTTY_MODS_NONE
        return text.withCString { pointer in
            key.text = pointer
            return ghostty_surface_key(surface, key)
        }
    }

    /// Control and a letter key (⌃E, ⌃U), as the keys themselves; the shell's line editor acts on them.
    func sendControl(_ keyCode: UInt32, _ letter: Character) {
        guard let surface, let scalar = letter.unicodeScalars.first else { return }
        for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
            var key = ghostty_input_key_s()
            key.action = action
            key.keycode = keyCode
            key.mods = GHOSTTY_MODS_CTRL
            key.consumed_mods = GHOSTTY_MODS_NONE
            key.unshifted_codepoint = scalar.value
            _ = ghostty_surface_key(surface, key)
        }
    }

    /// Return, as the key itself.
    func sendReturn() {
        guard let surface else { return }
        for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
            var key = ghostty_input_key_s()
            key.action = action
            key.keycode = UInt32(kVK_Return)
            key.mods = GHOSTTY_MODS_NONE
            key.consumed_mods = GHOSTTY_MODS_NONE
            _ = ghostty_surface_key(surface, key)
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let string = markedText.string
            string.withCString { ghostty_surface_preedit(surface, $0, UInt(string.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil else { return }
        let chars = switch string {
        case let value as NSAttributedString: value.string
        case let value as String: value
        default: ""
        }
        unmarkText()
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(chars)
        } else if !chars.isEmpty {
            sendCommitted(text: chars) // dictation and the like
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let value as NSAttributedString: markedText = NSMutableAttributedString(attributedString: value)
        case let value as String: markedText = NSMutableAttributedString(string: value)
        default: return
        }
        if keyTextAccumulator == nil { syncPreedit() }
    }

    func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    func hasMarkedText() -> Bool { markedText.length > 0 }
    func markedRange() -> NSRange { markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange() }
    func selectedRange() -> NSRange { NSRange() }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Where an input method's candidate window goes: the cursor.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return .zero }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let rect = convert(NSRect(x: x, y: frame.height - y, width: width, height: height), to: nil)
        return window?.convertToScreen(rect) ?? rect
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeAlways],
            owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    override func mouseDown(with event: NSEvent) {
        lastMouseDown = .now
        button(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, event)
    }
    override func mouseUp(with event: NSEvent) {
        button(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, event)
        if let surface { ghostty_surface_mouse_pressure(surface, 0, 0) }
    }
    override func rightMouseDown(with event: NSEvent) {
        if !programTakesMouse(event) || !button(GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event) { super.rightMouseDown(with: event) }
    }
    override func rightMouseUp(with event: NSEvent) {
        if !button(GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event) { super.rightMouseUp(with: event) }
    }
    override func otherMouseDown(with event: NSEvent) { button(GHOSTTY_MOUSE_PRESS, Self.otherButton(event), event) }
    override func otherMouseUp(with event: NSEvent) { button(GHOSTTY_MOUSE_RELEASE, Self.otherButton(event), event) }
    override func mouseMoved(with event: NSEvent) { position(event) }
    override func mouseDragged(with event: NSEvent) { position(event) }
    override func rightMouseDragged(with event: NSEvent) { position(event) }
    override func otherMouseDragged(with event: NSEvent) { position(event) }
    override func mouseEntered(with event: NSEvent) { position(event) }

    override func mouseExited(with event: NSEvent) {
        // A drag keeps reporting through mouseDragged; otherwise -1 says the pointer left.
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        ghostty_surface_mouse_pos(surface, -1, -1, Self.mods(event.modifierFlags))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        let precise = event.hasPreciseScrollingDeltas
        let factor = precise ? 2.0 : 1.0
        let momentum: Int32 = switch event.momentumPhase {
        case .began: 1
        case .stationary: 2
        case .changed: 3
        case .ended: 4
        case .cancelled: 5
        case .mayBegin: 6
        default: 0
        }
        ghostty_surface_mouse_scroll(surface, event.scrollingDeltaX * factor, event.scrollingDeltaY * factor,
                                     (precise ? 1 : 0) | momentum << 1)
    }

    /// The program in the terminal (vim, tmux) reads the mouse; Shift keeps a click for the terminal, as in Ghostty.
    private func programTakesMouse(_ event: NSEvent) -> Bool {
        guard let surface else { return false }
        return ghostty_surface_mouse_captured(surface) && !event.modifierFlags.contains(.shift)
    }

    @discardableResult
    private func button(_ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e, _ event: NSEvent) -> Bool {
        guard let surface else { return false }
        return ghostty_surface_mouse_button(surface, state, button, Self.mods(event.modifierFlags))
    }

    private func position(_ event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, point.x, frame.height - point.y, Self.mods(event.modifierFlags))
    }

    // MARK: Edit menu and right-click menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard surface != nil, !programTakesMouse(event) else { return nil }
        let menu = NSMenu()
        for (title, action) in [("Copy", #selector(copySelection)), ("Paste", #selector(pasteClipboard)), ("Select All", #selector(selectAll))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    @objc(copy:) func copySelection(_ sender: Any?) { perform("copy_to_clipboard") }
    @objc(paste:) func pasteClipboard(_ sender: Any?) { perform("paste_from_clipboard") }
    override func selectAll(_ sender: Any?) { perform("select_all") }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let surface else { return false }
        return item.action != #selector(copySelection) || ghostty_surface_has_selection(surface)
    }

    /// One of libghostty's own actions, as its key would do it.
    private func perform(_ action: String) {
        if let surface { _ = ghostty_surface_binding_action(surface, action, UInt(action.utf8.count)) }
    }

    private static func otherButton(_ event: NSEvent) -> ghostty_input_mouse_button_e {
        switch event.buttonNumber {
        case 2: GHOSTTY_MOUSE_MIDDLE
        case 3: GHOSTTY_MOUSE_FOUR
        case 4: GHOSTTY_MOUSE_FIVE
        default: GHOSTTY_MOUSE_UNKNOWN
        }
    }

    // MARK: Event translation (Ghostty's NSEvent+Extension.swift and Ghostty.Input.swift)

    static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }
        let raw = flags.rawValue
        if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(mods)
    }

    static func flags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags = NSEvent.ModifierFlags()
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    /// Without `text` or `composing`, whose lifetimes the caller owns.
    static func keyEvent(_ event: NSEvent, _ action: ghostty_input_action_e,
                         translationMods: NSEvent.ModifierFlags? = nil) -> ghostty_input_key_s {
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(event.keyCode)
        key.mods = mods(event.modifierFlags)
        // Control and Command never make text; assume everything else did.
        key.consumed_mods = mods((translationMods ?? event.modifierFlags).subtracting([.control, .command]))
        if event.type == .keyDown || event.type == .keyUp,
           let scalar = event.characters(byApplyingModifiers: [])?.unicodeScalars.first {
            key.unshifted_codepoint = scalar.value
        }
        return key
    }

    /// The event's text for Ghostty: a control character without Control (Ghostty encodes those), and nothing
    /// for a function key's private-use character.
    static func ghosttyCharacters(_ event: NSEvent) -> String? {
        guard let characters = event.characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 { return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control)) }
            if (0xF700...0xF8FF).contains(scalar.value) { return nil }
        }
        return characters
    }

    /// A lone control character while an input method composes belongs to the input method.
    static func isComposingControl(_ text: String?, composing: Bool) -> Bool {
        guard composing, let text, text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first else { return false }
        return scalar.value < 0x20
    }

    private static var keyboardLayoutID: String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }
}
