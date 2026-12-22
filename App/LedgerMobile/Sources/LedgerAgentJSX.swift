import Foundation

/// Turns the JSX a reply writes in a `visual-jsx` block into plain
/// JavaScript, on the device and while it is still being written.
///
/// The source is the body of a component: statements, then the elements to
/// draw at the top level (or a `return`, or an `App` function). Elements
/// become `h(type, props, ...children)`; top-level ones are handed to
/// `__root`. Everything else is copied, with a call to `__t` added to loops
/// and function bodies, so a program that never ends is stopped.
///
/// With `partial`, a source that breaks off is closed where it can be: open
/// elements keep the children already written, and a tag, expression or
/// statement cut in the middle is left out until it is whole.
struct LedgerAgentJSX {
    struct Failure: LocalizedError, Equatable {
        var message: String
        var errorDescription: String? { message }
    }

    /// The source ended inside something that cannot be closed yet.
    private struct Incomplete: Error {}

    static func compile(_ source: String, partial: Bool = false) throws -> String {
        var compiler = LedgerAgentJSX(source, partial: partial)
        do {
            try compiler.script(closing: nil)
        } catch is Incomplete {
            guard partial else { throw Failure(message: String(localized: "JSX 没有写完整")) }
            compiler.out.removeSubrange(compiler.safe...)
        }
        return String(decoding: compiler.out, as: UTF8.self)
    }

    private let source: [UInt8]
    private let partial: Bool
    private var at = 0
    private var out: [UInt8] = []
    /// The output up to the last whole top-level statement.
    private var safe = 0
    /// Set once the source ran out and open elements were closed for it.
    private var cut = false
    private var depth = 0

    static let maximumDepth = 80

    private init(_ source: String, partial: Bool) {
        self.source = Array(source.utf8)
        self.partial = partial
    }

    // MARK: JavaScript

    /// What came before, which decides how `<` and `/` read.
    private enum Previous { case start, value, brace, symbol }

    private enum Bracket {
        case paren, square, brace
        /// `for (`, until its first semicolon has had the check added.
        case loop
        /// A function's parameters; the body follows.
        case parameters
    }

    private static let beforeExpression: Set<String> = [
        "return", "typeof", "case", "in", "of", "do", "else", "void", "delete", "new", "throw", "instanceof", "default",
        "yield", "await",
    ]

    /// Copies JavaScript up to `closing` at this level, or to the end of the
    /// source for the top level (`closing` nil).
    private mutating func script(closing: UInt8?) throws {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maximumDepth else { throw Failure(message: String(localized: "JSX 嵌套太深")) }
        let isTop = closing == nil
        var stack: [Bracket] = []
        var previous = Previous.start
        var word = ""
        var lineStart = true
        var afterArrow = false, inSignature = false, beforeBody = false
        while at < source.count {
            let byte = source[at]
            if byte == 10 || byte == 13 {
                lineStart = true
                emit(byte)
                at += 1
                if isTop, stack.isEmpty, previous == .value || previous == .brace { safe = out.count }
                continue
            }
            if byte == 32 || byte == 9 {
                emit(byte)
                at += 1
                continue
            }
            if starts("//") {
                while at < source.count, source[at] != 10 { at += 1 }
                continue
            }
            if starts("/*") {
                try skipComment()
                emit(32)
                continue
            }
            let wasLineStart = lineStart
            lineStart = false
            if stack.isEmpty, let closing, byte == closing { return }

            if Self.isWord(byte) {
                let start = at
                while at < source.count, Self.isWord(source[at]) { at += 1 }
                let isProperty = out.last(where: { $0 != 32 && $0 != 10 }) == UInt8(ascii: ".")
                word = isProperty ? "" : String(decoding: source[start..<at], as: UTF8.self)
                // A word the source ends on may still be growing.
                if at == source.count, partial, !isTop || !stack.isEmpty { throw Incomplete() }
                if isTop, stack.isEmpty, previous != .symbol, word == "import" || word == "export" {
                    skipModuleSyntax(word)
                    word = ""
                    continue
                }
                out.append(contentsOf: source[start..<at])
                previous = Self.beforeExpression.contains(word) ? .symbol : .value
                afterArrow = false
                if word == "function" { inSignature = true }
                continue
            }

            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                try copyString(quote: byte)
                previous = .value
            case UInt8(ascii: "`"):
                try copyTemplate()
                previous = .value
            case UInt8(ascii: "<") where startsElement(after: previous, lineStart: wasLineStart):
                let isRoot = isTop && stack.isEmpty && previous != .symbol
                if isRoot {
                    safe = out.count
                    write(";__root(")
                }
                at += 1
                try element()
                if isRoot { write(");") }
                previous = isRoot ? .start : .value
                if cut {
                    for bracket in stack.reversed() { emit(Self.closer(bracket)) }
                    if isTop { safe = out.count }
                    return
                }
                if isRoot { safe = out.count }
            case UInt8(ascii: "/") where previous != .value:
                try copyRegex()
                previous = .value
            case UInt8(ascii: "("):
                emit(byte)
                at += 1
                switch word {
                case "while":
                    write("__t(),")
                    stack.append(.paren)
                case "for": stack.append(.loop)
                default: stack.append(inSignature ? .parameters : .paren)
                }
                previous = .symbol
                inSignature = false
            case UInt8(ascii: "["):
                emit(byte)
                at += 1
                stack.append(.square)
                previous = .symbol
            case UInt8(ascii: "{"):
                emit(byte)
                at += 1
                stack.append(.brace)
                if afterArrow || beforeBody { write("__t();") }
                previous = .start
                beforeBody = false
            case UInt8(ascii: ")"), UInt8(ascii: "]"), UInt8(ascii: "}"):
                guard let open = stack.popLast(), Self.closer(open) == byte else {
                    throw Failure(message: String(localized: "括号不配对：多了一个 \(String(UnicodeScalar(byte)))"))
                }
                emit(byte)
                at += 1
                previous = byte == UInt8(ascii: "}") ? .brace : .value
                if case .parameters = open { beforeBody = true }
            case UInt8(ascii: ";"):
                emit(byte)
                at += 1
                if case .loop? = stack.last {
                    stack[stack.count - 1] = .paren
                    write("__t()")
                    var next = at
                    while next < source.count, source[next] == 32 || source[next] == 10 { next += 1 }
                    if next < source.count, source[next] != byte { write(",") }
                }
                previous = .start
                if isTop, stack.isEmpty { safe = out.count }
            default:
                if starts("=>") {
                    write("=>")
                    at += 2
                    previous = .symbol
                    afterArrow = true
                    word = ""
                    continue
                }
                if starts("++") || starts("--") {
                    emit(byte)
                    emit(byte)
                    at += 2
                } else {
                    emit(byte)
                    at += 1
                    previous = .symbol
                }
            }
            word = ""
            afterArrow = false
        }
        if !isTop || !stack.isEmpty { throw Incomplete() }
        if !partial { safe = out.count }
        if partial { out.removeSubrange(safe...) }
    }

    private func startsElement(after previous: Previous, lineStart: Bool) -> Bool {
        guard at + 1 < source.count else { return previous != .value }
        let next = source[at + 1]
        let opens = next == UInt8(ascii: ">") || Self.isLetter(next)
        // A statement without its semicolon, then an element on its own line.
        return opens && (previous != .value || lineStart)
    }

    /// Drops an `import` line, and `export default` before what it exports.
    private mutating func skipModuleSyntax(_ word: String) {
        if word == "import" {
            while at < source.count, source[at] != 10, source[at] != UInt8(ascii: ";") { at += 1 }
            return
        }
        while at < source.count, source[at] == 32 { at += 1 }
        if starts("default ") { at += 8 }
    }

    private mutating func skipComment() throws {
        at += 2
        while at < source.count {
            if starts("*/") {
                at += 2
                return
            }
            at += 1
        }
        throw Incomplete()
    }

    private mutating func copyString(quote: UInt8) throws {
        emit(quote)
        at += 1
        while at < source.count {
            let byte = source[at]
            emit(byte)
            at += 1
            if byte == UInt8(ascii: "\\"), at < source.count {
                emit(source[at])
                at += 1
            } else if byte == quote {
                return
            }
        }
        throw Incomplete()
    }

    private mutating func copyTemplate() throws {
        emit(source[at])
        at += 1
        while at < source.count {
            let byte = source[at]
            if starts("${") {
                write("${")
                at += 2
                try script(closing: UInt8(ascii: "}"))
                guard !cut, at < source.count else { throw Incomplete() }
                continue
            }
            emit(byte)
            at += 1
            if byte == UInt8(ascii: "\\"), at < source.count {
                emit(source[at])
                at += 1
            } else if byte == UInt8(ascii: "`") {
                return
            }
        }
        throw Incomplete()
    }

    private mutating func copyRegex() throws {
        var inClass = false
        emit(source[at])
        at += 1
        while at < source.count, source[at] != 10 {
            let byte = source[at]
            emit(byte)
            at += 1
            if byte == UInt8(ascii: "\\"), at < source.count {
                emit(source[at])
                at += 1
            } else if byte == UInt8(ascii: "[") {
                inClass = true
            } else if byte == UInt8(ascii: "]") {
                inClass = false
            } else if byte == UInt8(ascii: "/"), !inClass {
                return
            }
        }
        throw Incomplete()
    }

    // MARK: Elements

    /// An element or fragment, after its `<`.
    private mutating func element() throws {
        depth += 1
        defer { depth -= 1 }
        guard depth <= Self.maximumDepth else { throw Failure(message: String(localized: "JSX 嵌套太深")) }
        let name = tagName()
        guard at < source.count else { throw Incomplete() }
        write("h(")
        if name.isEmpty {
            write("__fragment")
        } else if let first = name.utf8.first, Self.isUppercase(first) {
            write(name)
        } else {
            write("\"\(name)\"")
        }
        write(",{")
        while true {
            try skipSpace()
            guard at < source.count else { throw Incomplete() }
            if starts("/>") {
                at += 2
                write("})")
                return
            }
            // The slash of a `/>` still on its way.
            if source[at] == UInt8(ascii: "/"), at + 1 == source.count { throw Incomplete() }
            if source[at] == UInt8(ascii: ">") {
                at += 1
                break
            }
            try attribute(in: name)
        }
        write("}")
        try children(of: name)
        write(")")
    }

    private mutating func attribute(in tag: String) throws {
        if source[at] == UInt8(ascii: "{") {
            at += 1
            try expression()
            write(",")
            return
        }
        let name = tagName()
        guard !name.isEmpty else {
            throw Failure(message: String(localized: "<\(tag)> 的属性写法不对，在 \(String(UnicodeScalar(source[at]))) 处"))
        }
        write("\"\(name)\":")
        try skipSpace()
        guard at < source.count else { throw Incomplete() }
        guard source[at] == UInt8(ascii: "=") else {
            write("true,")
            return
        }
        at += 1
        try skipSpace()
        guard at < source.count else { throw Incomplete() }
        switch source[at] {
        case UInt8(ascii: "\""), UInt8(ascii: "'"):
            let quote = source[at]
            let start = at + 1
            guard let end = source[start...].firstIndex(of: quote) else { throw Incomplete() }
            write(Self.literal(Self.unescaped(String(decoding: source[start..<end], as: UTF8.self))))
            at = end + 1
        case UInt8(ascii: "{"):
            at += 1
            write("(")
            try expression()
            write(")")
        case UInt8(ascii: "<"):
            at += 1
            try element()
            if cut { throw Incomplete() }
        default:
            throw Failure(message: String(localized: "<\(tag)> 的 \(name) 要写成 \"文字\" 或 {表达式}"))
        }
        write(",")
    }

    /// The JavaScript up to the `}` that closes it, which is consumed.
    private mutating func expression() throws {
        try script(closing: UInt8(ascii: "}"))
        if cut { throw Incomplete() }
        guard at < source.count else { throw Incomplete() }
        at += 1
    }

    private mutating func children(of name: String) throws {
        while true {
            let start = at
            while at < source.count, source[at] != UInt8(ascii: "<"), source[at] != UInt8(ascii: "{") { at += 1 }
            if let text = Self.text(String(decoding: source[start..<at], as: UTF8.self)) {
                write("," + Self.literal(text))
            }
            guard at < source.count else { return try breakOff() }
            let mark = out.count
            if starts("</") {
                let close = at
                at += 2
                let closing = tagName()
                try skipSpace()
                guard at < source.count else { return try breakOff() }
                guard closing == name, source[at] == UInt8(ascii: ">") else {
                    let written = String(decoding: source[close...min(at, source.count - 1)], as: UTF8.self)
                    throw Failure(message: String(localized: "<\(name)> 没有正确关闭，写成了 \(written)"))
                }
                at += 1
                return
            }
            do {
                write(",")
                if source[at] == UInt8(ascii: "<") {
                    at += 1
                    try element()
                } else {
                    at += 1
                    let before = out.count
                    write("(")
                    try script(closing: UInt8(ascii: "}"))
                    if !cut {
                        guard at < source.count else { throw Incomplete() }
                        at += 1
                    }
                    // `{/* a comment */}` leaves nothing behind.
                    if out[(before + 1)...].allSatisfy({ $0 == 32 || $0 == 10 }) { write("null") }
                    write(")")
                }
                if cut { return }
            } catch is Incomplete {
                out.removeSubrange(mark...)
                return try breakOff()
            }
        }
    }

    /// The source ended among an element's children.
    private mutating func breakOff() throws {
        guard partial else { throw Incomplete() }
        at = source.count
        cut = true
    }

    private mutating func tagName() -> String {
        let start = at
        while at < source.count, Self.isWord(source[at]) || source[at] == UInt8(ascii: "-") || source[at] == UInt8(ascii: ".") { at += 1 }
        return String(decoding: source[start..<at], as: UTF8.self)
    }

    private mutating func skipSpace() throws {
        while at < source.count {
            if [32, 9, 10, 13].contains(source[at]) {
                at += 1
            } else if starts("/*") {
                try skipComment()
            } else {
                return
            }
        }
    }

    // MARK: Text

    /// JSX text as it draws: each line trimmed at a line break, blank lines
    /// dropped, the rest joined by a space; nil when nothing is left.
    private static func text(_ raw: String) -> String? {
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        let kept = lines.enumerated().compactMap { index, line -> String? in
            var line = line
            if index > 0 { line = line.drop { $0 == " " || $0 == "\t" } }
            if index < lines.count - 1 { while let last = line.last, last == " " || last == "\t" { line.removeLast() } }
            return line.isEmpty ? nil : String(line)
        }
        return kept.isEmpty ? nil : unescaped(kept.joined(separator: " "))
    }

    private static func unescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"), ("&nbsp;", "\u{a0}"), ("&amp;", "&")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// `text` as a JavaScript string.
    static func literal(_ text: String) -> String {
        guard let data = try? JSONEncoder().encode(text) else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Bytes

    private mutating func emit(_ byte: UInt8) { out.append(byte) }
    private mutating func write(_ text: String) { out.append(contentsOf: text.utf8) }

    private func starts(_ text: StaticString) -> Bool {
        let count = text.utf8CodeUnitCount
        guard at + count <= source.count else { return false }
        return text.withUTF8Buffer { buffer in (0..<count).allSatisfy { source[at + $0] == buffer[$0] } }
    }

    private static func closer(_ bracket: Bracket) -> UInt8 {
        switch bracket {
        case .paren, .loop, .parameters: UInt8(ascii: ")")
        case .square: UInt8(ascii: "]")
        case .brace: UInt8(ascii: "}")
        }
    }

    private static func isUppercase(_ byte: UInt8) -> Bool { (65...90).contains(byte) }
    private static func isLetter(_ byte: UInt8) -> Bool { isUppercase(byte) || (97...122).contains(byte) }
    private static func isWord(_ byte: UInt8) -> Bool {
        isLetter(byte) || (48...57).contains(byte) || byte == 95 || byte == 36 || byte >= 128
    }
}
