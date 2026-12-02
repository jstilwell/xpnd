import Foundation

enum TemplateToken: Equatable, Sendable {
    case text(String)
    /// `raw` is the exact source text, including `#{`, `}` and any backslashes.
    case variable(name: String, argument: String?, raw: String)
}

enum Template {
    /// Splits snippet text into literal text and `#{name:argument}` variables.
    /// Anything that starts with `#{` but isn't a well-formed variable stays text.
    static func parse(_ text: String) -> [TemplateToken] { parseWithRanges(text).map(\.token) }

    /// `parse`, with where each token sits in UTF-16 units, as `NSTextView` counts.
    static func parseWithRanges(_ text: String) -> [(token: TemplateToken, range: NSRange)] {
        let chars = Array(text)
        var tokens: [(token: TemplateToken, range: NSRange)] = []
        var pending = ""
        var offset = 0 // UTF-16 offset of chars[i]
        var pendingStart = 0
        var i = 0
        // An argument ran off the end: no `}` is left that a later variable could end at (a later scan reaches each
        // `}` in the same escape state), so the rest is text. Without this, every unclosed `#{x:` rescanned to the end.
        var exhausted = false
        func flush() {
            guard !pending.isEmpty else { return }
            tokens.append((.text(pending), NSRange(location: pendingStart, length: offset - pendingStart)))
            pending = ""
        }
        while i < chars.count {
            if !exhausted, let (token, end) = variable(in: chars, at: i, ranOff: &exhausted) {
                flush()
                let length = chars[i..<end].reduce(0) { $0 + $1.utf16.count }
                tokens.append((token, NSRange(location: offset, length: length)))
                offset += length
                i = end
            } else {
                if pending.isEmpty { pendingStart = offset }
                pending.append(chars[i])
                offset += chars[i].utf16.count
                i += 1
            }
        }
        flush()
        return tokens
    }

    /// The variable whose source covers `utf16Offset`, if it reads as one.
    static func variable(at utf16Offset: Int, in text: String) -> (range: NSRange, variable: Variable)? {
        for (token, range) in parseWithRanges(text) where range.location <= utf16Offset && utf16Offset < NSMaxRange(range) {
            guard case let .variable(name, argument, _) = token,
                  case .success(let variable) = Variable.parse(name: name, argument: argument) else { return nil }
            return (range, variable)
        }
        return nil
    }

    private static func variable(in chars: [Character], at start: Int, ranOff: inout Bool) -> (TemplateToken, Int)? {
        guard chars[start] == "#", start + 1 < chars.count, chars[start + 1] == "{" else { return nil }
        var i = start + 2
        let nameStart = i
        while i < chars.count, let a = chars[i].asciiValue, (a | 0x20) >= 0x61, (a | 0x20) <= 0x7A { i += 1 }
        guard i > nameStart, i < chars.count else { return nil }
        let name = String(chars[nameStart..<i])
        var argument: String?
        if chars[i] == ":" {
            i += 1
            var arg = ""
            while i < chars.count, chars[i] != "}" {
                if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "}" || chars[i + 1] == "\\" {
                    i += 1
                }
                arg.append(chars[i])
                i += 1
            }
            if i >= chars.count { ranOff = true }
            argument = arg
        }
        guard i < chars.count, chars[i] == "}" else { return nil }
        return (.variable(name: name, argument: argument, raw: String(chars[start...i])), i + 1)
    }
}
