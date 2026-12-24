import Foundation

/// Turns typed keys into expansions: matches the typing buffer against the library, evaluates the
/// snippet, then plays it. A connection or folder string deletes itself and hands off to `onActivate`.
/// Only one expansion or connection action runs at a time. Never log the buffer or any text.
@MainActor final class ExpansionEngine {
    /// Tuning value: lets the keyword's last keystroke, which the listen-only tap sees before the
    /// target app does, land there before the backspaces that delete it.
    static let typedKeywordSettle: Duration = .milliseconds(20)
    /// Tuning value: lets a folder string's backspaces reach the app before the quick menu becomes the key
    /// window, which would swallow them.
    static let folderDeleteSettle: Duration = .milliseconds(100)
    /// How many characters typed during an expansion are kept and typed again after it.
    static let keptLimit = 64

    var isEnabled = true { didSet { if !isEnabled { cancelEvaluation() } } }
    /// How a snippet without its own matching mode matches (Settings → Text Expansion).
    var defaultMatching = MatchingMode.loose
    /// Called once a snippet's text is in the app, typed or picked (the sound in Settings → Text Expansion).
    var onExpanded: @MainActor () -> Void = {}
    private(set) var isExpanding = false
    private(set) var buffer = TypingBuffer()
    /// The expansion a typed keyword started, so tests can await it.
    private(set) var pendingExpansion: Task<Void, Never>?
    /// The snippet being evaluated, so leaving its app can stop its scripts. Playing isn't
    /// cancelled: a paste cut short would restore the clipboard before the app read it.
    private var evaluation: Task<Result<[PlayStep], ExpansionError>, Never>?
    /// Keys typed into the app since a typed keyword fired (see `keep`). Never log them.
    private enum Kept { case off, keeping(String), lost }
    private var kept = Kept.off

    private let store: SnippetStore
    private let connections: ConnectionStore
    private let player: Player
    private let makeContext: @MainActor (ExpansionTrigger) -> any EvaluationContext
    private let notify: @MainActor (String) -> Void
    private let frontmostPID: @MainActor () -> pid_t?
    private let onActivate: @MainActor (ActivationTarget, pid_t?) async -> Void

    /// The libraries `activations` and `candidates` were built from, as the stores last returned them: once an equal
    /// value is adopted, later compares share its storage and return at once instead of comparing every snippet's text
    /// on each key.
    private var seenSnippets = SnippetLibrary.empty
    private var seenConnections = ConnectionLibrary.empty
    private var seenMatching = MatchingMode.loose
    /// `KeywordNamespace`'s answers are too slow to work out per key inside the event tap's callback, so they're kept
    /// until either library changes.
    private var activations: [String: ActivationTarget] = [:]
    /// The snippets a typed keyword can match: enabled, and not also a connection's string.
    private var candidates: [Snippet] = []

    init(
        store: SnippetStore, connections: ConnectionStore, player: Player,
        makeContext: @escaping @MainActor (ExpansionTrigger) -> any EvaluationContext,
        notify: @escaping @MainActor (String) -> Void,
        frontmostPID: @escaping @MainActor () -> pid_t?,
        onActivate: @escaping @MainActor (ActivationTarget, pid_t?) async -> Void
    ) {
        self.store = store
        self.connections = connections
        self.player = player
        self.makeContext = makeContext
        self.notify = notify
        self.frontmostPID = frontmostPID
        self.onActivate = onActivate
    }

    /// `targetsXpnd`: the key goes to one of xpnd's own windows (Settings, the picker). Expanding
    /// there would edit xpnd's own fields, so it never does, and the buffer starts over.
    func handle(_ input: KeyInput, targetsXpnd: Bool = false) {
        guard !targetsXpnd else { return buffer.apply(.reset) }
        if isExpanding { keep(input) }
        let snippetsOK = store.loadError == nil, connectionsOK = connections.loadError == nil
        // A dropped key breaks the run of typing, so a keyword can't span it. The in-flight expansion
        // doesn't read the buffer, so resetting it then is safe.
        guard isEnabled, !isExpanding, snippetsOK || connectionsOK else { return buffer.apply(.reset) }
        refreshNamespace()
        // A strict keyword fires on the space or punctuation after it, which is already in the app.
        // A longer string that continues with this character is still being typed.
        if snippetsOK, let boundary = Self.boundary(of: input),
           let snippet = Matcher.strict(word: buffer.text, boundary: boundary, in: candidates),
           !activations.keys.contains(where: { $0.hasPrefix(buffer.text + String(boundary)) }) {
            kept = .keeping("")
            let typed = String(boundary)
            return start { await self.run(snippet, deletingCharacters: snippet.keyword.count + 1, boundary: typed, into: $0) }
        }
        buffer.apply(input)
        let text = buffer.text
        let snippet = snippetsOK ? Matcher.instant(text, in: candidates) : nil
        if connectionsOK, let target = activations[text], text.count > snippet?.keyword.count ?? 0 {
            kept = .keeping("")
            start { await self.activate(target, deletingCharacters: text.count, in: $0) }
        } else if let snippet {
            kept = .keeping("")
            start { await self.run(snippet, deletingCharacters: snippet.keyword.count, into: $0) }
        }
    }

    private static func boundary(of input: KeyInput) -> Character? {
        switch input {
        case .boundary(let s), .characters(let s):
            guard s.count == 1, let c = s.first, Matcher.isBoundary(c) else { return nil }
            return c
        default:
            return nil
        }
    }

    /// Typed into the app while a typed keyword's expansion is in flight. They land after the keyword, so the
    /// delete takes them too and they're typed again after the expansion. A backspace takes back the last one; any
    /// other key may have moved the caret, and then the expansion is cancelled rather than deleting a guess.
    private func keep(_ input: KeyInput) {
        guard case .keeping(let current) = kept else { return }
        switch input {
        case .characters(let s), .boundary(let s):
            kept = current.count + s.count <= Self.keptLimit ? .keeping(current + s) : .lost
        case .backspace:
            kept = current.isEmpty ? .lost : .keeping(String(current.dropLast()))
        case .ignore:
            break // a dead key: its character comes with the next key
        case .reset:
            kept = .lost
        }
    }

    private func refreshNamespace() {
        let snippets = store.library, connections = connections.library
        let changed = seenSnippets != snippets || seenConnections != connections || seenMatching != defaultMatching
        seenSnippets = snippets
        seenConnections = connections
        seenMatching = defaultMatching
        guard changed else { return }
        let namespace = KeywordNamespace(snippets: snippets, connections: connections)
        activations = namespace.activations
        let duplicates = namespace.crossFileDuplicates
        // Resolved here, so `Matcher` sees every snippet's mode.
        candidates = snippets.activeSnippets.filter { !duplicates.contains($0.keyword) }.map {
            var snippet = $0
            snippet.matching = snippet.matching(default: defaultMatching)
            return snippet
        }
    }

    /// `work` gets the app the string was typed in.
    private func start(_ work: @escaping @MainActor (pid_t?) async -> Void) {
        buffer.apply(.reset)
        // Claimed now, so nothing typed before the task starts can begin a second expansion.
        isExpanding = true
        let target = frontmostPID()
        pendingExpansion = Task {
            try? await Task.sleep(for: Self.typedKeywordSettle)
            await work(target)
        }
    }

    /// Runs `body` once no action is in flight, with no suspension in between, so it can't land in
    /// a paste's settle. Skips `body` if the task is cancelled while waiting.
    func whenIdle(_ body: @MainActor () -> Void) async {
        // Polled: only `isExpanding` knows when an action ends, and a few ms is nothing here.
        while isExpanding, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
        if !Task.isCancelled { body() }
    }

    /// Runs `body` as the one action in flight, or returns false without running it if another is.
    func exclusive(_ body: @MainActor () async -> Void) async -> Bool {
        guard !isExpanding else { return false }
        isExpanding = true
        defer { isExpanding = false }
        await body()
        return true
    }

    func resetBuffer() {
        buffer.apply(.reset)
    }

    /// A click may move the caret, as an arrow key does, so a typed keyword's expansion in flight is cancelled rather
    /// than deleting wherever the click landed. A click in xpnd's own windows (the snippet's form) leaves it be.
    func mouseDown(onXpnd: Bool) {
        buffer.apply(.reset)
        if !onXpnd, case .keeping = kept { kept = .lost }
    }

    /// Stops the running evaluation's scripts; the expansion then ends without changing anything.
    func cancelEvaluation() {
        evaluation?.cancel()
    }

    /// Says so and does nothing while another expansion is in flight: its paste would capture this one's text as
    /// the clipboard to restore. Inserts into the app in front when called.
    func expand(_ snippet: Snippet, deletingCharacters: Int) async {
        guard !isExpanding else { return notify(ExpansionError.busy.message) }
        isExpanding = true
        await run(snippet, deletingCharacters: deletingCharacters, trigger: .picker, into: frontmostPID())
    }

    /// `target`: the app the keyword was typed in. If another app is in front once evaluation ends
    /// (the user switched while the form was open or a script ran), nothing is deleted or pasted.
    /// `boundary`: the space or punctuation that fired a strict keyword, typed again after the text.
    private func run(
        _ snippet: Snippet, deletingCharacters: Int, boundary: String? = nil, trigger: ExpansionTrigger = .typed, into target: pid_t?
    ) async {
        defer {
            isExpanding = false
            kept = .off
        }
        do throws(ExpansionError) {
            // Evaluation fails before anything on screen changes, so the keyword stays.
            let context = makeContext(trigger)
            let evaluation = Task { () -> Result<[PlayStep], ExpansionError> in
                do throws(ExpansionError) { return .success(try await Evaluator.evaluate(snippet, context: context)) }
                catch { return .failure(error) }
            }
            self.evaluation = evaluation
            let result = await evaluation.value
            self.evaluation = nil
            guard !evaluation.isCancelled, frontmostPID() == target else { throw isEnabled ? .targetAppChanged : .expansionTurnedOff }
            let steps = try result.get()
            try await player.play(steps, deletingCharacters: deletingCharacters, tail: { [self] in
                defer { kept = .off }
                switch kept {
                case .off: return ("", 0)
                case .lost: return nil
                case .keeping(let typed):
                    // Opening an app or running a Shortcut may move the typing elsewhere: nowhere to put them back.
                    if !typed.isEmpty, steps.contains(where: \.isAction) { return nil }
                    // After a trailing key (Enter), the boundary would land past it; the user's own keys still follow.
                    return ((steps.endsInText ? boundary ?? "" : "") + typed, typed.count)
                }
            }, targetInFront: { [self] in frontmostPID() == target })
            onExpanded()
        } catch {
            notify(error.message)
        }
    }

    /// `target`: the app the string was typed in. It must stay in front through the delete, so
    /// nothing is removed from, or connected relative to, the wrong app.
    private func activate(_ action: ActivationTarget, deletingCharacters: Int, in target: pid_t?) async {
        defer {
            isExpanding = false
            kept = .off
        }
        do throws(ExpansionError) {
            guard frontmostPID() == target else { throw .targetAppChanged }
            try await player.play([], deletingCharacters: deletingCharacters, tail: { [self] in
                defer { kept = .off }
                if case .keeping(let typed) = kept { return (typed, typed.count) }
                return nil
            })
            if case .folder = action { try? await Task.sleep(for: Self.folderDeleteSettle) }
            guard frontmostPID() == target else { throw .targetAppChanged }
            await onActivate(action, target)
        } catch {
            notify(error.message)
        }
    }
}
