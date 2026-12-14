import Foundation

enum MatchingMode: String, Codable, Sendable {
    case strict, loose

    var title: String { self == .strict ? "Strict" : "Loose" }
}

struct Snippet: Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var keyword: String
    /// nil follows Settings → Text Expansion → Matching.
    var matching: MatchingMode?
    var enabled = true
    var text: String

    func matching(default fallback: MatchingMode) -> MatchingMode { matching ?? fallback }
}

struct SnippetGroup: Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var description = ""
    var enabled = true
    var snippets: [Snippet]
}

struct SnippetLibrary: Hashable, Sendable {
    var groups: [SnippetGroup]

    static let empty = SnippetLibrary(groups: [])

    /// Enabled snippets in enabled groups.
    var activeSnippets: [Snippet] {
        groups.filter(\.enabled).flatMap(\.snippets).filter(\.enabled)
    }

    /// Every snippet's keyword, disabled ones included: none of them can go to a connection.
    var keywords: Set<String> { Set(groups.flatMap(\.snippets).map(\.keyword)) }

    /// Includes disabled snippets, so helpers used only via `#{combo:}` can stay off.
    func snippet(keyword: String) -> Snippet? {
        groups.lazy.flatMap(\.snippets).first { $0.keyword == keyword }
    }

    var duplicateKeywords: [String] {
        let counts = Dictionary(grouping: groups.flatMap(\.snippets), by: \.keyword).mapValues(\.count)
        return counts.filter { $0.value > 1 }.keys.sorted()
    }
}
