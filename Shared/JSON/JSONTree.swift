import Foundation

/// A parsed JSON document. Every value is a node in one flat array in document order, so a node's
/// descendants are the `size - 1` nodes right after it and its next sibling is at `node + size`.
/// Strings and numbers stay undecoded: nodes point into the original bytes, which keeps parsing
/// fast, memory low and numbers exact.
final class JSONTree {
    enum Kind: UInt8 { case object, array, string, number, bool, null }

    struct Node {
        /// String contents (inside the quotes), or the whole token / container.
        var start: Int32
        var length: Int32
        /// Member name inside the quotes; -1 for array elements and top-level values.
        var keyStart: Int32
        var keyLength: Int32
        var parent: Int32
        /// Nodes in this subtree, including itself.
        var size: Int32 = 1
        /// Direct children.
        var count: Int32 = 0
        /// Position within the parent.
        var index: Int32
        var depth: Int32
        var kind: Kind
        /// The string value / key contains backslash escapes and must be decoded before use.
        var escaped: Bool
        var keyEscaped: Bool

        var isContainer: Bool { kind == .object || kind == .array }
    }

    let bytes: [UInt8]
    let nodes: [Node]
    /// The value shown. Node 0 is a synthetic array holding the top-level values: with exactly one
    /// (the usual case) that value is the root; with several (JSON Lines) node 0 itself is.
    let root: Int

    private init(bytes: [UInt8], nodes: [Node], root: Int) {
        self.bytes = bytes
        self.nodes = nodes
        self.root = root
    }

    static func load(_ data: Data) -> Result<JSONTree, JSONParseError> {
        let bytes = [UInt8](data)
        guard bytes.count < Int32.max else {
            return .failure(JSONParseError(message: "The file is too large (2 GB at most)", offset: 0, line: 1, column: 1))
        }
        var parser = Parser(capacity: bytes.count)
        do {
            try bytes.withUnsafeBufferPointer { try parser.run($0) }
        } catch let error as JSONParseError {
            return .failure(error)
        } catch {
            return .failure(JSONParseError(message: "\(error)", offset: 0, line: 1, column: 1))
        }
        let topLevel = parser.nodes[0].count
        guard topLevel > 0 else {
            return .failure(JSONParseError(message: "The file contains no JSON value", offset: 0, line: 1, column: 1))
        }
        return .success(JSONTree(bytes: bytes, nodes: parser.nodes, root: topLevel == 1 ? 1 : 0))
    }

    // MARK: - Structure

    var rootIsContainer: Bool { nodes[root].isContainer }

    /// Depth as drawn: the root's children (or a scalar root) sit at 0.
    func displayDepth(_ node: Int) -> Int {
        Int(nodes[node].depth - nodes[root].depth) - (rootIsContainer ? 1 : 0)
    }

    /// Calls `body` with each direct child of `node`, stopping when it returns false.
    @inline(__always)
    func forEachChild(_ node: Int, _ body: (Int) -> Bool) {
        var child = node + 1
        let end = node + Int(nodes[node].size)
        while child < end {
            if !body(child) { return }
            child += Int(nodes[child].size)
        }
    }

    func isArrayElement(_ node: Int) -> Bool {
        node != root && node > 0 && nodes[Int(nodes[node].parent)].kind == .array
    }

    // MARK: - Text

    /// The member name, decoded; nil for array elements and the root.
    func key(_ node: Int) -> String? {
        let n = nodes[node]
        guard n.keyStart >= 0, node != root else { return nil }
        return decode(start: Int(n.keyStart), length: Int(n.keyLength), escaped: n.keyEscaped)
    }

    /// A string's full decoded value, or a scalar's token.
    func scalarText(_ node: Int) -> String {
        let n = nodes[node]
        if n.kind == .string { return decode(start: Int(n.start), length: Int(n.length), escaped: n.escaped) }
        return String(decoding: bytes[Int(n.start)..<Int(n.start + n.length)], as: UTF8.self)
    }

    /// A scalar as shown on one line: at most `limit` bytes of source, strings quoted, and line
    /// breaks and other control characters left as visible escapes.
    func displayText(_ node: Int, limit: Int) -> (text: String, truncated: Bool) {
        let n = nodes[node]
        guard n.kind == .string else {
            let length = min(Int(n.length), limit)
            return (String(decoding: bytes[Int(n.start)..<Int(n.start) + length], as: UTF8.self), length < n.length)
        }
        let truncated = Int(n.length) > limit
        let text = decode(start: Int(n.start), length: Int(n.length), escaped: n.escaped,
                          limit: limit, visibleEscapes: true)
        return ("\"" + text + (truncated ? "…" : "\""), truncated)
    }

    /// Decodes JSON string contents (without the quotes), reading at most `limit` bytes of source.
    /// With `visibleEscapes`, control characters stay escaped (`\n`) so the result fits on one line.
    func decode(start: Int, length: Int, escaped: Bool, limit: Int = .max, visibleEscapes: Bool = false) -> String {
        let fullEnd = start + length
        var end = start + min(length, limit)
        if end < fullEnd {
            // Don't cut a multi-byte character in half.
            while end > start, bytes[end] & 0xC0 == 0x80 { end -= 1 }
        }
        guard escaped else { return String(decoding: bytes[start..<end], as: UTF8.self) }

        var out: [UInt8] = []
        out.reserveCapacity(end - start)
        var i = start
        while i < end {
            let c = bytes[i]
            guard c == Byte.backslash, i + 1 < fullEnd else {
                out.append(c)
                i += 1
                continue
            }
            let e = bytes[i + 1]
            switch e {
            case Byte.n, Byte.t, Byte.r, Byte.b, Byte.f:
                if visibleEscapes {
                    out.append(c)
                    out.append(e)
                } else {
                    out.append(e == Byte.n ? 0x0A : e == Byte.t ? 0x09 : e == Byte.r ? 0x0D : e == Byte.b ? 0x08 : 0x0C)
                }
                i += 2
            case Byte.u:
                guard i + 6 <= fullEnd, var scalar = hex4(i + 2) else {
                    out.append(c)
                    i += 1
                    continue
                }
                let escapeStart = i
                i += 6
                if (0xD800..<0xDC00).contains(scalar), i + 6 <= fullEnd, bytes[i] == Byte.backslash,
                   bytes[i + 1] == Byte.u, let low = hex4(i + 2), (0xDC00..<0xE000).contains(low) {
                    scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    i += 6
                }
                if visibleEscapes, scalar < 0x20 || scalar == 0x7F {
                    out.append(contentsOf: bytes[escapeStart..<i])
                } else {
                    out.append(contentsOf: String(Unicode.Scalar(scalar).map(Character.init) ?? "\u{FFFD}").utf8)
                }
            default:
                // \" \\ \/ (and anything else, leniently, as itself)
                out.append(e)
                i += 2
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func hex4(_ at: Int) -> UInt32? {
        var value: UInt32 = 0
        for k in 0..<4 {
            let c = bytes[at + k]
            let digit: UInt8
            switch c {
            case 0x30...0x39: digit = c - 0x30
            case 0x41...0x46: digit = c - 0x41 + 10
            case 0x61...0x66: digit = c - 0x61 + 10
            default: return nil
            }
            value = value << 4 | UInt32(digit)
        }
        return value
    }

    // MARK: - Paths

    /// The node's location in jq syntax (`.users[3].name`), which the filter accepts too.
    /// `generic` writes `[]` for array positions, so the path matches the same field in every element.
    func path(of node: Int, generic: Bool = false) -> String {
        var parts: [String] = []
        var n = node
        while n != root, n > 0 {
            if isArrayElement(n) {
                parts.append(generic ? "[]" : "[\(nodes[n].index)]")
            } else if let key = key(n) {
                parts.append(Self.isIdentifier(key) ? "." + key : "[" + Self.quoted(key) + "]")
            }
            n = Int(nodes[n].parent)
        }
        // A leading `[]` adds nothing: the filter's first step matches at any depth anyway.
        if generic { while parts.last == "[]" { parts.removeLast() } }
        let path = parts.reversed().joined()
        return path.hasPrefix(".") ? path : "." + path
    }

    static func isIdentifier(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first, first == "_" || first.properties.isAlphabetic else { return false }
        return key.unicodeScalars.allSatisfy { $0 == "_" || $0.properties.isAlphabetic || ("0"..."9").contains($0) }
    }

    static func quoted(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    // MARK: - Serializing

    /// The node as JSON, indented with two spaces (or minified), stopping after about `limit` bytes.
    func json(of node: Int, pretty: Bool = true, limit: Int = .max) -> (text: String, truncated: Bool) {
        var out: [UInt8] = []
        var closers: [(end: Int, byte: UInt8)] = []
        var first = true
        let end = node + Int(nodes[node].size)

        func newline() {
            guard pretty else { return }
            out.append(0x0A)
            out.append(contentsOf: repeatElement(0x20, count: closers.count * 2))
        }

        var i = node
        while i < end {
            if out.count > limit { return (String(decoding: out, as: UTF8.self) + "\n…", true) }
            while let top = closers.last, i >= top.end {
                closers.removeLast()
                newline()
                out.append(top.byte)
                first = false
            }
            if !first { out.append(Byte.comma) }
            if !closers.isEmpty { newline() }
            let n = nodes[i]
            if i != node, n.keyStart >= 0 {
                out.append(Byte.quote)
                out.append(contentsOf: bytes[Int(n.keyStart)..<Int(n.keyStart + n.keyLength)])
                out.append(Byte.quote)
                out.append(Byte.colon)
                if pretty { out.append(0x20) }
            }
            switch n.kind {
            case .object, .array:
                let (open, close) = n.kind == .object ? (Byte.openBrace, Byte.closeBrace) : (Byte.openBracket, Byte.closeBracket)
                out.append(open)
                if n.count == 0 {
                    out.append(close)
                    first = false
                } else {
                    closers.append((i + Int(n.size), close))
                    first = true
                }
            case .string:
                out.append(Byte.quote)
                out.append(contentsOf: bytes[Int(n.start)..<Int(n.start + n.length)])
                out.append(Byte.quote)
                first = false
            default:
                out.append(contentsOf: bytes[Int(n.start)..<Int(n.start + n.length)])
                first = false
            }
            i += 1
        }
        while let top = closers.popLast() {
            newline()
            out.append(top.byte)
        }
        return (String(decoding: out, as: UTF8.self), false)
    }
}

struct JSONParseError: Error {
    let message: String
    let offset: Int
    let line: Int
    let column: Int
}

enum Byte {
    static let quote = UInt8(ascii: "\"")
    static let backslash = UInt8(ascii: "\\")
    static let slash = UInt8(ascii: "/")
    static let star = UInt8(ascii: "*")
    static let comma = UInt8(ascii: ",")
    static let colon = UInt8(ascii: ":")
    static let openBrace = UInt8(ascii: "{")
    static let closeBrace = UInt8(ascii: "}")
    static let openBracket = UInt8(ascii: "[")
    static let closeBracket = UInt8(ascii: "]")
    static let minus = UInt8(ascii: "-")
    static let plus = UInt8(ascii: "+")
    static let dot = UInt8(ascii: ".")
    static let zero = UInt8(ascii: "0")
    static let nine = UInt8(ascii: "9")
    static let b = UInt8(ascii: "b")
    static let e = UInt8(ascii: "e")
    static let E = UInt8(ascii: "E")
    static let f = UInt8(ascii: "f")
    static let n = UInt8(ascii: "n")
    static let r = UInt8(ascii: "r")
    static let t = UInt8(ascii: "t")
    static let u = UInt8(ascii: "u")
}

/// A non-recursive parser (deep nesting can't overflow the stack). Beyond strict JSON it accepts
/// what real-world files contain: a byte-order mark, `//` and `/* */` comments, trailing commas,
/// and several values in a row (JSON Lines), which become a top-level array.
private struct Parser {
    typealias Node = JSONTree.Node
    static let maxDepth = 10_000

    var nodes: [Node] = []
    private var stack: [Int] = []

    init(capacity: Int) {
        nodes.reserveCapacity(max(16, capacity / 12))
    }

    mutating func run(_ p: UnsafeBufferPointer<UInt8>) throws {
        nodes.append(Node(start: 0, length: Int32(p.count), keyStart: -1, keyLength: 0, parent: -1,
                          index: 0, depth: 0, kind: .array, escaped: false, keyEscaped: false))
        stack = [0]
        var i = 0
        if p.count >= 3, p[0] == 0xEF, p[1] == 0xBB, p[2] == 0xBF { i = 3 }
        var key: (start: Int32, length: Int32, escaped: Bool) = (-1, 0, false)

        while true {
            // Expecting a value — or, between top-level values, possibly the end of the input.
            i = try skip(p, i)
            if stack.count == 1, i == p.count { break }
            guard i < p.count else { throw error(p, "Unexpected end of file", i) }

            let parent = stack[stack.count - 1]
            var node = Node(start: Int32(i), length: 1, keyStart: key.start, keyLength: key.length,
                            parent: Int32(parent), index: nodes[parent].count, depth: Int32(stack.count),
                            kind: .null, escaped: false, keyEscaped: key.escaped)
            key = (-1, 0, false)
            nodes[parent].count += 1
            var opened = false

            switch p[i] {
            case Byte.openBrace, Byte.openBracket:
                node.kind = p[i] == Byte.openBrace ? .object : .array
                opened = true
                i += 1
            case Byte.quote:
                let (end, escaped) = try string(p, i + 1)
                node.kind = .string
                node.start = Int32(i + 1)
                node.length = Int32(end - i - 1)
                node.escaped = escaped
                i = end + 1
            case Byte.minus, Byte.zero...Byte.nine:
                node.kind = .number
                i = try number(p, i)
                node.length = Int32(i) - node.start
            case Byte.t:
                i = try literal(p, i, "true")
                node.kind = .bool
                node.length = 4
            case Byte.f:
                i = try literal(p, i, "false")
                node.kind = .bool
                node.length = 5
            case Byte.n:
                i = try literal(p, i, "null")
                node.kind = .null
                node.length = 4
            default:
                throw error(p, stack.count == 1 && nodes.count > 1 ? "Unexpected text after the JSON value" : "Expected a value", i)
            }
            nodes.append(node)
            if opened {
                guard stack.count < Self.maxDepth else { throw error(p, "Nested too deeply", i) }
                stack.append(nodes.count - 1)
            }

            // After a value: close finished containers and find out what comes next.
            var expectKey = false
            while true {
                let top = stack[stack.count - 1]
                if top == 0 { break }
                i = try skip(p, i)
                let isObject = nodes[top].kind == .object
                let close = isObject ? Byte.closeBrace : Byte.closeBracket
                guard i < p.count else {
                    throw error(p, "Unexpected end of file: missing \(isObject ? "}" : "]")", Int(nodes[top].start))
                }
                if p[i] == close {
                    nodes[top].length = Int32(i + 1) - nodes[top].start
                    nodes[top].size = Int32(nodes.count - top)
                    stack.removeLast()
                    opened = false
                    i += 1
                    continue
                }
                if opened {
                    expectKey = isObject
                    break
                }
                guard p[i] == Byte.comma else { throw error(p, "Expected , or \(isObject ? "}" : "]")", i) }
                i = try skip(p, i + 1)
                if i < p.count, p[i] == close { continue } // trailing comma
                expectKey = isObject
                break
            }

            if expectKey {
                guard i < p.count, p[i] == Byte.quote else { throw error(p, "Expected a quoted key", i) }
                let (end, escaped) = try string(p, i + 1)
                key = (Int32(i + 1), Int32(end - i - 1), escaped)
                i = try skip(p, end + 1)
                guard i < p.count, p[i] == Byte.colon else { throw error(p, "Expected : after the key", i) }
                i += 1
            }
        }
        nodes[0].size = Int32(nodes.count)
    }

    /// Whitespace and comments.
    private func skip(_ p: UnsafeBufferPointer<UInt8>, _ from: Int) throws -> Int {
        var i = from
        while i < p.count {
            switch p[i] {
            case 0x20, 0x0A, 0x0D, 0x09:
                i += 1
            case Byte.slash where i + 1 < p.count && p[i + 1] == Byte.slash:
                i += 2
                while i < p.count, p[i] != 0x0A { i += 1 }
            case Byte.slash where i + 1 < p.count && p[i + 1] == Byte.star:
                let start = i
                i += 2
                while i + 1 < p.count, !(p[i] == Byte.star && p[i + 1] == Byte.slash) { i += 1 }
                guard i + 1 < p.count else { throw error(p, "Unterminated comment", start) }
                i += 2
            default:
                return i
            }
        }
        return i
    }

    /// Scans string contents starting after the opening quote; returns the closing quote's offset.
    private func string(_ p: UnsafeBufferPointer<UInt8>, _ from: Int) throws -> (end: Int, escaped: Bool) {
        var i = from
        var escaped = false
        while i < p.count {
            let c = p[i]
            if c == Byte.quote { return (i, escaped) }
            if c == Byte.backslash {
                escaped = true
                i += 2
                continue
            }
            if c == 0x0A { break }
            i += 1
        }
        throw error(p, "Unterminated string", from - 1)
    }

    private func number(_ p: UnsafeBufferPointer<UInt8>, _ from: Int) throws -> Int {
        var i = from
        func digits() -> Bool {
            let start = i
            while i < p.count, (Byte.zero...Byte.nine).contains(p[i]) { i += 1 }
            return i > start
        }
        if p[i] == Byte.minus { i += 1 }
        guard digits() else { throw error(p, "Invalid number", from) }
        if i < p.count, p[i] == Byte.dot {
            i += 1
            guard digits() else { throw error(p, "Invalid number", from) }
        }
        if i < p.count, p[i] == Byte.e || p[i] == Byte.E {
            i += 1
            if i < p.count, p[i] == Byte.plus || p[i] == Byte.minus { i += 1 }
            guard digits() else { throw error(p, "Invalid number", from) }
        }
        return i
    }

    private func literal(_ p: UnsafeBufferPointer<UInt8>, _ from: Int, _ word: StaticString) throws -> Int {
        let count = word.utf8CodeUnitCount
        guard from + count <= p.count,
              memcmp(p.baseAddress! + from, word.utf8Start, count) == 0 else {
            throw error(p, "Expected a value", from)
        }
        return from + count
    }

    private func error(_ p: UnsafeBufferPointer<UInt8>, _ message: String, _ offset: Int) -> JSONParseError {
        var line = 1
        var lineStart = 0
        for k in 0..<min(offset, p.count) where p[k] == 0x0A {
            line += 1
            lineStart = k + 1
        }
        return JSONParseError(message: message, offset: offset, line: line, column: offset - lineStart + 1)
    }
}
