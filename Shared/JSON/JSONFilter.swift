import Foundation

/// What's typed into the filter bar.
///
///     text            values containing "text"
///     .key            members named "key", at any depth, with everything inside them
///     .a.b            "b" directly inside an "a"; arrays in between are looked through
///     .sub.descr      a name nothing has exactly matches names starting with it (.substances.description)
///     .desc* .*Id     names matching a pattern (`*` is any run of characters)
///     [0] [-1] []     array elements: by index (negative counts from the end), or all of them
///     ."a b" .["a.b"] quoted names: always exact          .*  any member
///     .key text       within those members, values containing "text"
///
/// Matching ignores case unless the query contains an uppercase letter (smart case).
struct JSONQuery {
    enum Segment: Equatable {
        /// A member name; all digits also matches that array index (`.items.0`). Unless quoted,
        /// a name with `*` is a pattern, and a name no member has exactly matches as a prefix.
        case key(String, quoted: Bool)
        case index(Int)
        case anyElement
        case anyMember
    }

    struct SyntaxError: Error {
        let message: String
    }

    /// nil: search every value.
    let path: [Segment]?
    let text: String
    let caseSensitive: Bool

    var isEmpty: Bool { path == nil && text.isEmpty }

    init(_ string: String) throws {
        let query = string.trimmingCharacters(in: .whitespaces)
        caseSensitive = query.contains { $0.isUppercase }
        guard query.first == "." || query.first == "[" else {
            path = nil
            text = query
            return
        }

        let chars = Array(query)
        var i = 0
        var segments: [Segment] = []

        func quoted() throws -> String {
            i += 1
            var out = ""
            while i < chars.count, chars[i] != "\"" {
                if chars[i] == "\\", i + 1 < chars.count { i += 1 }
                out.append(chars[i])
                i += 1
            }
            guard i < chars.count else { throw SyntaxError(message: "Missing closing quote") }
            i += 1
            return out
        }

        while i < chars.count, !chars[i].isWhitespace {
            if chars[i] == "." {
                i += 1
                if i == chars.count || chars[i].isWhitespace {
                    if segments.isEmpty { break } // "." alone: the whole document
                    throw SyntaxError(message: "Missing a key after .")
                }
                switch chars[i] {
                case "\"": segments.append(.key(try quoted(), quoted: true))
                case "[": continue // jq's `.["key"]`
                case ".", "]": throw SyntaxError(message: "Missing a key after .")
                default:
                    var name = ""
                    while i < chars.count, !chars[i].isWhitespace, !".[]\"".contains(chars[i]) {
                        name.append(chars[i])
                        i += 1
                    }
                    segments.append(name == "*" ? .anyMember : .key(name, quoted: false))
                }
            } else if chars[i] == "[" {
                i += 1
                var inner = ""
                if i < chars.count, chars[i] == "\"" {
                    segments.append(.key(try quoted(), quoted: true))
                } else {
                    while i < chars.count, chars[i] != "]", !chars[i].isWhitespace {
                        inner.append(chars[i])
                        i += 1
                    }
                    if inner.isEmpty || inner == "*" {
                        segments.append(.anyElement)
                    } else if let index = Int(inner) {
                        segments.append(.index(index))
                    } else {
                        throw SyntaxError(message: "Use [0], [-1], [] or [\"key\"]")
                    }
                }
                guard i < chars.count, chars[i] == "]" else { throw SyntaxError(message: "Missing ]") }
                i += 1
            } else {
                throw SyntaxError(message: "Unexpected \(chars[i])")
            }
        }
        path = segments.isEmpty ? nil : segments
        text = String(chars[i...]).trimmingCharacters(in: .whitespaces)
    }
}

/// The outcome of filtering: what matched, and which nodes stay on screen to show it in context.
struct JSONFilterResult {
    let query: JSONQuery
    /// Matching nodes in document order.
    let matches: [Int]
    /// Matches, their ancestors, and — for members matched by path alone — everything inside them.
    let included: [Bool]

    /// Some path step matched names only by their beginning, because nothing matched exactly.
    let partial: Bool

    /// Members matched by path alone are marked by their key; everything else by the matched text.
    var highlightsKeys: Bool { query.path != nil && query.text.isEmpty }

    func isMatch(_ node: Int) -> Bool {
        let i = matches.lowerBound(node)
        return i < matches.count && matches[i] == node
    }
}

enum JSONFilter {
    /// Runs `query` over the whole document. Returns nil if `isCancelled` turns true meanwhile.
    static func run(_ query: JSONQuery, on tree: JSONTree, isCancelled: () -> Bool = { false }) -> JSONFilterResult? {
        let root = tree.root
        let end = root + Int(tree.nodes[root].size)
        let scope = tree.rootIsContainer ? root + 1 : root
        let text = query.text.isEmpty ? nil : TextMatcher(query.text, caseSensitive: query.caseSensitive)
        var matches: [Int] = []
        var withContents = false
        var partial = false
        var cancelled = false

        tree.bytes.withUnsafeBufferPointer { p in
            tree.nodes.withUnsafeBufferPointer { nodes in
                func checkCancelled(_ i: Int) -> Bool {
                    if i & 0xFFFF == 0, isCancelled() { cancelled = true }
                    return cancelled
                }

                guard let path = query.path else {
                    for j in scope..<end where !nodes[j].isContainer {
                        if checkCancelled(j) { return }
                        if text!.matches(p, tree, j) { matches.append(j) }
                    }
                    return
                }

                // Each step tries exact names first, and only if none match, names starting with it.
                var current: [Int] = []
                for (number, segment) in path.enumerated() {
                    var step = Step(segment, caseSensitive: query.caseSensitive)
                    var next: [Int] = []
                    while true {
                        if number == 0 {
                            for j in scope..<end {
                                if checkCancelled(j) { return }
                                if step.matches(p, tree, nodes, j) { next.append(j) }
                            }
                        } else {
                            for (k, node) in current.enumerated() {
                                if checkCancelled(k) { return }
                                step.collect(below: node, p, tree, nodes, into: &next)
                            }
                        }
                        guard next.isEmpty, let prefix = step.prefixFallback else { break }
                        step = prefix
                        partial = true
                    }
                    // Nested matches can reach the same node twice.
                    next.sort()
                    current = next.enumerated().compactMap { $0.offset > 0 && next[$0.offset - 1] == $0.element ? nil : $0.element }
                }

                guard let text else {
                    matches = current
                    withContents = true
                    return
                }
                var coveredUntil = 0
                for member in current {
                    let start = max(member, coveredUntil)
                    let stop = member + Int(nodes[member].size)
                    guard start < stop else { continue }
                    for j in start..<stop where !nodes[j].isContainer {
                        if checkCancelled(j) { return }
                        if text.matches(p, tree, j) { matches.append(j) }
                    }
                    coveredUntil = stop
                }
            }
        }
        if cancelled { return nil }

        var included = [Bool](repeating: false, count: tree.nodes.count)
        var n = root
        while n >= 0 {
            included[n] = true
            n = Int(tree.nodes[n].parent)
        }
        var coveredUntil = 0
        for match in matches {
            var ancestor = Int(tree.nodes[match].parent)
            while ancestor >= 0, !included[ancestor] {
                included[ancestor] = true
                ancestor = Int(tree.nodes[ancestor].parent)
            }
            if withContents {
                let stop = match + Int(tree.nodes[match].size)
                if match >= coveredUntil {
                    for j in match..<stop { included[j] = true }
                    coveredUntil = stop
                }
            } else {
                included[match] = true
            }
        }
        return JSONFilterResult(query: query, matches: matches, included: included, partial: partial)
    }
}

/// One compiled path segment.
private struct Step {
    let segment: JSONQuery.Segment
    let key: KeyMatcher?

    private let caseSensitive: Bool

    init(_ segment: JSONQuery.Segment, caseSensitive: Bool, mode: KeyMatcher.Mode? = nil) {
        self.segment = segment
        self.caseSensitive = caseSensitive
        if case .key(let name, let quoted) = segment {
            key = KeyMatcher(name, caseSensitive: caseSensitive,
                             mode: mode ?? (!quoted && name.contains("*") ? .pattern : .exact))
        } else {
            key = nil
        }
    }

    /// The same step matching names by their beginning; nil for quoted names, patterns, and non-names.
    var prefixFallback: Step? {
        guard case .key(_, quoted: false) = segment, key?.mode == .exact else { return nil }
        return Step(segment, caseSensitive: caseSensitive, mode: .prefix)
    }

    func matches(_ p: UnsafeBufferPointer<UInt8>, _ tree: JSONTree, _ nodes: UnsafeBufferPointer<JSONTree.Node>, _ node: Int) -> Bool {
        switch segment {
        case .key: return key!.matches(p, tree, nodes, node)
        case .index(let index):
            guard tree.isArrayElement(node) else { return false }
            let position = Int(nodes[node].index)
            return index >= 0 ? position == index : position == Int(nodes[Int(nodes[node].parent)].count) + index
        case .anyElement: return tree.isArrayElement(node)
        case .anyMember: return true
        }
    }

    /// Appends the children of `node` that match, looking through arrays for named keys
    /// (`.users.name` finds the name of every user).
    func collect(below node: Int, _ p: UnsafeBufferPointer<UInt8>, _ tree: JSONTree,
                 _ nodes: UnsafeBufferPointer<JSONTree.Node>, into out: inout [Int]) {
        let looksThroughArrays = key.map { $0.index == nil } ?? false
        var pending = [node]
        while let parent = pending.popLast() {
            let isArray = nodes[parent].kind == .array
            tree.forEachChild(parent) { child in
                if matches(p, tree, nodes, child) {
                    out.append(child)
                } else if isArray, looksThroughArrays, nodes[child].isContainer {
                    pending.append(child)
                }
                return true
            }
        }
    }
}

private struct KeyMatcher {
    enum Mode { case exact, prefix, pattern }

    let name: String
    let mode: Mode
    /// All-digit names also match that array index — only when matching exactly.
    let index: Int?
    private let bytes: [UInt8]
    private let fold: Bool
    private let caseSensitive: Bool
    private let isASCII: Bool
    /// A pattern's text between the `*`s, compared in the key's case when case-sensitive.
    private let parts: [String]

    init(_ name: String, caseSensitive: Bool, mode: Mode) {
        self.name = name
        self.mode = mode
        self.caseSensitive = caseSensitive
        isASCII = name.allSatisfy(\.isASCII)
        index = mode == .exact && name.allSatisfy(\.isASCII) && name.allSatisfy(\.isNumber) ? Int(name) : nil
        bytes = caseSensitive ? Array(name.utf8) : Array(name.utf8).map(lowercasedASCII)
        fold = !caseSensitive
        parts = (caseSensitive ? name : name.lowercased()).split(separator: "*", omittingEmptySubsequences: false).map(String.init)
    }

    func matches(_ p: UnsafeBufferPointer<UInt8>, _ tree: JSONTree, _ nodes: UnsafeBufferPointer<JSONTree.Node>, _ node: Int) -> Bool {
        let n = nodes[node]
        guard n.keyStart >= 0, node != tree.root else {
            guard let index, tree.isArrayElement(node) else { return false }
            return Int(n.index) == index
        }
        if mode == .pattern {
            let key = tree.key(node) ?? ""
            return Self.matches(caseSensitive ? key : key.lowercased(), parts)
        }
        if n.keyEscaped || (fold && !isASCII) {
            let key = caseSensitive ? tree.key(node) ?? "" : (tree.key(node) ?? "").lowercased()
            let wanted = caseSensitive ? name : name.lowercased()
            return mode == .exact ? key == wanted : key.hasPrefix(wanted)
        }
        let length = Int(n.keyLength)
        guard mode == .exact ? length == bytes.count : length >= bytes.count else { return false }
        let start = Int(n.keyStart)
        for k in 0..<bytes.count {
            let c = fold ? lowercasedASCII(p[start + k]) : p[start + k]
            if c != bytes[k] { return false }
        }
        return true
    }

    /// `parts` is a pattern split at its `*`s: the first part starts the key, the last ends it,
    /// and the ones between appear in order.
    private static func matches(_ key: String, _ parts: [String]) -> Bool {
        guard let first = parts.first, let last = parts.last, key.hasPrefix(first) else { return false }
        var rest = key.dropFirst(first.count)
        for part in parts.dropFirst().dropLast() where !part.isEmpty {
            guard let range = rest.range(of: part) else { return false }
            rest = rest[range.upperBound...]
        }
        return rest.hasSuffix(last)
    }
}

/// Substring search over a scalar's source bytes (decoded first only when it has escapes).
struct TextMatcher {
    private let needle: [UInt8]
    private let fold: Bool
    /// Case-insensitive non-ASCII text: compared as decoded strings instead.
    private let unicode: String?

    init(_ text: String, caseSensitive: Bool) {
        let utf8 = Array(text.utf8)
        if caseSensitive {
            needle = utf8
            fold = false
            unicode = nil
        } else if utf8.allSatisfy({ $0 < 0x80 }) {
            needle = utf8.map(lowercasedASCII)
            fold = true
            unicode = nil
        } else {
            needle = []
            fold = false
            unicode = text
        }
    }

    func matches(_ p: UnsafeBufferPointer<UInt8>, _ tree: JSONTree, _ node: Int) -> Bool {
        let n = tree.nodes[node]
        if let unicode {
            return tree.scalarText(node).range(of: unicode, options: .caseInsensitive) != nil
        }
        if n.kind == .string, n.escaped {
            let decoded = Array(tree.scalarText(node).utf8)
            return decoded.withUnsafeBufferPointer { search($0, 0, decoded.count) }
        }
        return search(p, Int(n.start), Int(n.length))
    }

    private func search(_ p: UnsafeBufferPointer<UInt8>, _ start: Int, _ length: Int) -> Bool {
        let m = needle.count
        guard m > 0 else { return true }
        guard length >= m else { return false }
        if !fold {
            return needle.withUnsafeBufferPointer { memmem(p.baseAddress! + start, length, $0.baseAddress!, m) != nil }
        }
        let first = needle[0]
        let last = start + length - m
        var i = start
        while i <= last {
            if lowercasedASCII(p[i]) == first {
                var k = 1
                while k < m, lowercasedASCII(p[i + k]) == needle[k] { k += 1 }
                if k == m { return true }
            }
            i += 1
        }
        return false
    }
}

@inline(__always)
private func lowercasedASCII(_ c: UInt8) -> UInt8 {
    c &- 0x41 < 26 ? c | 0x20 : c
}

extension Array where Element: Comparable {
    /// Index of the first element not less than `value`, in a sorted array.
    func lowerBound(_ value: Element) -> Int {
        var low = 0
        var high = count
        while low < high {
            let mid = (low + high) / 2
            if self[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
