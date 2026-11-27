import AppKit

/// Draws the rows of a JSON tree that are on screen — and only those, so a document with millions
/// of values opens and scrolls like a small one. `rows` lists the shown nodes in document order:
/// collapsing a node drops its descendants from it, a filter drops everything that didn't match.
final class JSONOutlineView: NSView {
    private(set) var tree: JSONTree?
    private(set) var rows: [Int32] = []
    private(set) var filter: JSONFilterResult?
    private(set) var selection: Int?
    private var collapsed: [Bool] = []
    /// The unfiltered view's collapsed nodes, put back when the filter is cleared.
    private var savedCollapsed: [Bool]?

    var onSelectionChange: (() -> Void)?
    /// A printable key typed into the tree, to start filtering with.
    var onTypeToFilter: ((String) -> Void)?
    var onShowValue: ((Int) -> Void)?
    var onCancel: (() -> Void)?
    var menuProvider: ((Int) -> NSMenu?)?
    var onFirstDraw: (() -> Void)?

    private var font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private(set) var rowHeight: CGFloat = 21
    private var indent: CGFloat = 17
    private var lineHeight: CGFloat = 16
    private let padding = NSSize(width: 10, height: 6)
    private let truncating: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: - Content

    func show(_ tree: JSONTree, keepingState: Bool) {
        if filter != nil {
            collapsed = savedCollapsed ?? collapsed
            savedCollapsed = nil
            filter = nil
        }
        // A reload that kept the shape (values edited) keeps what was collapsed and selected.
        let sameShape = keepingState && self.tree?.nodes.count == tree.nodes.count
        self.tree = tree
        if !sameShape {
            collapsed = [Bool](repeating: false, count: tree.nodes.count)
            selection = nil
        }
        rebuildRows()
        onSelectionChange?()
    }

    func setFont(_ font: NSFont) {
        self.font = font
        let size = font.pointSize
        lineHeight = ceil(font.ascender - font.descender + font.leading)
        rowHeight = max(lineHeight + 4, round(size * 1.6))
        indent = round(size * 1.3)
        updateFrame()
        needsDisplay = true
    }

    func setFilter(_ result: JSONFilterResult?) {
        guard let tree else { return }
        if let result {
            if filter == nil { savedCollapsed = collapsed }
            filter = result
            collapsed = [Bool](repeating: false, count: tree.nodes.count)
            rebuildRows()
            scroll(.zero)
            select(result.matches.first, scroll: .visible)
        } else {
            guard filter != nil else { return }
            filter = nil
            collapsed = savedCollapsed ?? collapsed
            savedCollapsed = nil
            // Land on what was found, in its full context.
            if let selection { expandAncestors(of: selection) }
            rebuildRows()
            if let selection, let row = row(of: selection) { scrollToRow(row, center: true) }
        }
    }

    private func rebuildRows() {
        rows = []
        if let tree {
            let root = tree.root
            rows = tree.rootIsContainer ? computeRows(root + 1, root + Int(tree.nodes[root].size)) : [Int32(root)]
        }
        if let selection, row(of: selection) == nil { self.selection = nearestShownAncestor(of: selection) }
        updateFrame()
        needsDisplay = true
    }

    private func computeRows(_ from: Int, _ to: Int) -> [Int32] {
        guard let tree else { return [] }
        var out: [Int32] = []
        let included = filter?.included
        if included == nil { out.reserveCapacity(min(to - from, 1 << 20)) }
        tree.nodes.withUnsafeBufferPointer { nodes in
            collapsed.withUnsafeBufferPointer { collapsed in
                var j = from
                while j < to {
                    if let included, !included[j] {
                        j += Int(nodes[j].size)
                        continue
                    }
                    out.append(Int32(j))
                    j += collapsed[j] ? Int(nodes[j].size) : 1
                }
            }
        }
        return out
    }

    /// Re-lists the rows inside `node` after its (or its descendants') collapsed state changed.
    private func refreshRows(inside node: Int) {
        guard let tree, let row = row(of: node) else { return rebuildRows() }
        let end = node + Int(tree.nodes[node].size)
        let stop = rows.lowerBound(Int32(end))
        rows.replaceSubrange(row + 1..<stop, with: collapsed[node] ? [] : computeRows(node + 1, end))
        if let selection, self.row(of: selection) == nil { self.selection = node }
        updateFrame()
        needsDisplay = true
        onSelectionChange?()
    }

    // MARK: - Expanding and collapsing

    func isCollapsed(_ node: Int) -> Bool { collapsed[node] }

    func setCollapsed(_ node: Int, _ value: Bool, recursive: Bool = false) {
        guard let tree, tree.nodes[node].isContainer else { return }
        if recursive {
            for j in node..<node + Int(tree.nodes[node].size) where tree.nodes[j].isContainer { collapsed[j] = value }
        } else {
            collapsed[node] = value
        }
        refreshRows(inside: node)
    }

    /// Shows `level` levels below the root (`Int.max`: everything).
    func expand(toLevel level: Int) {
        guard let tree else { return }
        for j in 0..<tree.nodes.count where tree.nodes[j].isContainer {
            collapsed[j] = level != .max && tree.displayDepth(j) >= level - 1
        }
        rebuildRows()
        if let selection, let row = row(of: selection) { scrollToRow(row, center: true) }
        onSelectionChange?()
    }

    private func expandAncestors(of node: Int) {
        guard let tree else { return }
        var n = Int(tree.nodes[node].parent)
        while n >= 0 {
            collapsed[n] = false
            n = Int(tree.nodes[n].parent)
        }
    }

    private func nearestShownAncestor(of node: Int) -> Int? {
        guard let tree else { return nil }
        var n = node
        while n >= 0 {
            if row(of: n) != nil { return n }
            n = Int(tree.nodes[n].parent)
        }
        return nil
    }

    // MARK: - Selection

    enum Scroll { case none, visible, center }

    func select(_ node: Int?, scroll: Scroll = .visible) {
        if let selection, let row = row(of: selection) { setNeedsDisplay(rect(ofRow: row)) }
        if let node, row(of: node) == nil {
            expandAncestors(of: node)
            rebuildRows()
        }
        selection = node
        if let node, let row = row(of: node) {
            setNeedsDisplay(rect(ofRow: row))
            switch scroll {
            case .none: break
            case .visible: scrollToRow(row, center: false)
            case .center: scrollToRow(row, center: !visibleRect.contains(rect(ofRow: row)))
            }
        }
        onSelectionChange?()
    }

    /// Selects the next (or previous) filter match after the selection, wrapping around.
    func selectMatch(forward: Bool) {
        guard let matches = filter?.matches, !matches.isEmpty else { return NSSound.beep() }
        let current = selection ?? (forward ? -1 : Int.max)
        let next: Int
        if forward {
            let i = matches.lowerBound(current + 1)
            next = matches[i < matches.count ? i : 0]
        } else {
            let i = matches.lowerBound(current) - 1
            next = matches[i >= 0 ? i : matches.count - 1]
        }
        select(next, scroll: .center)
    }

    private func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        let current = selection.flatMap(row(of:)) ?? (delta > 0 ? -1 : rows.count)
        select(Int(rows[min(max(current + delta, 0), rows.count - 1)]))
    }

    // MARK: - Geometry

    func row(of node: Int) -> Int? {
        let i = rows.lowerBound(Int32(node))
        return i < rows.count && rows[i] == node ? i : nil
    }

    private func row(at point: NSPoint) -> Int? {
        let row = Int(floor((point.y - padding.height) / rowHeight))
        return rows.indices.contains(row) ? row : nil
    }

    func rect(ofRow row: Int) -> NSRect {
        NSRect(x: 0, y: padding.height + CGFloat(row) * rowHeight, width: bounds.width, height: rowHeight)
    }

    func rect(of node: Int) -> NSRect? {
        row(of: node).map(rect(ofRow:))
    }

    private func scrollToRow(_ row: Int, center: Bool) {
        let rect = rect(ofRow: row)
        if center {
            scroll(NSPoint(x: 0, y: max(0, rect.midY - visibleRect.height / 2)))
        } else {
            scrollToVisible(rect.insetBy(dx: 0, dy: -rowHeight / 2))
        }
    }

    private func updateFrame() {
        guard let clip = enclosingScrollView?.contentView else { return }
        let height = max(clip.bounds.height, CGFloat(rows.count) * rowHeight + 2 * padding.height)
        let size = NSSize(width: clip.bounds.width, height: height)
        if frame.size != size { setFrameSize(size) }
    }

    override func resize(withOldSuperviewSize oldSize: NSSize) {
        super.resize(withOldSuperviewSize: oldSize)
        updateFrame()
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Palette.background.setFill()
        dirtyRect.fill()
        if let tree, !rows.isEmpty {
            let first = max(0, Int(floor((dirtyRect.minY - padding.height) / rowHeight)))
            let last = min(rows.count - 1, Int(floor((dirtyRect.maxY - padding.height) / rowHeight)))
            if first <= last {
                for row in first...last { drawRow(row, tree) }
            }
        }
        if let onFirstDraw {
            self.onFirstDraw = nil
            onFirstDraw()
        }
    }

    private func drawRow(_ row: Int, _ tree: JSONTree) {
        let node = Int(rows[row])
        let n = tree.nodes[node]
        let rect = rect(ofRow: row)

        if node == selection {
            (window?.isKeyWindow == true ? Palette.selection : Palette.inactiveSelection).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 0), xRadius: 4, yRadius: 4).fill()
        }

        let depth = tree.displayDepth(node)
        Palette.guide.setFill()
        for level in 0..<depth {
            let x = round(padding.width + CGFloat(level) * indent + indent / 2)
            NSRect(x: x, y: rect.minY, width: 1, height: rect.height).fill()
        }

        let x = padding.width + CGFloat(depth) * indent
        if n.isContainer, n.count > 0 {
            drawChevron(center: NSPoint(x: x + indent / 2, y: rect.midY), expanded: !collapsed[node])
        }
        let textX = x + indent
        guard textX < bounds.width - padding.width else { return }
        rowText(node, tree).draw(with: NSRect(x: textX, y: rect.minY + (rect.height - lineHeight) / 2,
                                              width: bounds.width - textX - padding.width, height: lineHeight),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func drawChevron(center c: NSPoint, expanded: Bool) {
        let a = max(2.5, round(font.pointSize * 0.25 * 2) / 2)
        let path = NSBezierPath()
        if expanded {
            path.move(to: NSPoint(x: c.x - a, y: c.y - a / 2))
            path.line(to: NSPoint(x: c.x, y: c.y + a / 2))
            path.line(to: NSPoint(x: c.x + a, y: c.y - a / 2))
        } else {
            path.move(to: NSPoint(x: c.x - a / 2, y: c.y - a))
            path.line(to: NSPoint(x: c.x + a / 2, y: c.y))
            path.line(to: NSPoint(x: c.x - a / 2, y: c.y + a))
        }
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        Palette.muted.setStroke()
        path.stroke()
    }

    /// `key: value`, or for containers `key  {3}` when expanded and a preview when collapsed.
    private func rowText(_ node: Int, _ tree: JSONTree) -> NSAttributedString {
        let n = tree.nodes[node]
        let out = NSMutableAttributedString()
        func add(_ string: String, _ color: NSColor) {
            out.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]))
        }

        if let key = tree.key(node) {
            add(Self.oneLine(key, limit: 300), Palette.Syntax.key)
        } else if tree.isArrayElement(node) {
            add(String(n.index), Palette.muted)
        }
        let label = NSRange(location: 0, length: out.length)
        let separator = label.length > 0 ? ": " : ""

        switch n.kind {
        case .object, .array:
            let object = n.kind == .object
            if n.count == 0 {
                add(separator, Palette.muted)
                add(object ? "{}" : "[]", Palette.muted)
            } else if collapsed[node] {
                add(separator, Palette.muted)
                appendPreview(of: node, tree, to: out)
            } else {
                add(label.length > 0 ? "  " : "", Palette.muted)
                add(object ? "{\(n.count)}" : "[\(n.count)]", Palette.muted)
            }
        default:
            add(separator, Palette.muted)
            add(tree.displayText(node, limit: 1000).text, Self.color(for: n.kind))
        }

        if let filter, filter.isMatch(node) {
            var range = label
            if !filter.highlightsKeys {
                let value = NSRange(location: label.length, length: out.length - label.length)
                range = (out.string as NSString).range(of: filter.query.text, options: filter.query.caseSensitive ? [] : .caseInsensitive, range: value)
            }
            if range.location != NSNotFound, range.length > 0 {
                out.addAttribute(.backgroundColor, value: Palette.match, range: range)
            }
        }
        out.addAttribute(.paragraphStyle, value: truncating, range: NSRange(location: 0, length: out.length))
        return out
    }

    /// Chrome-style preview of a collapsed container: `{name: "Ada", age: 36, …}`, `(3) [1, 2, 3]`.
    private func appendPreview(of node: Int, _ tree: JSONTree, to out: NSMutableAttributedString) {
        let n = tree.nodes[node]
        let object = n.kind == .object
        func add(_ string: String, _ color: NSColor) {
            out.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]))
        }
        if !object { add("(\(n.count)) ", Palette.muted) }
        add(object ? "{" : "[", Palette.muted)
        var shown = 0
        let budget = out.length + 160
        tree.forEachChild(node) { child in
            if shown > 0 { add(", ", Palette.muted) }
            if out.length > budget {
                add("…", Palette.muted)
                return false
            }
            if object, let key = tree.key(child) {
                add(Self.oneLine(key, limit: 40), Palette.Syntax.key)
                add(": ", Palette.muted)
            }
            let c = tree.nodes[child]
            if c.isContainer {
                let open = c.kind == .object ? "{" : "["
                let close = c.kind == .object ? "}" : "]"
                add(open + (c.count == 0 ? "" : "…") + close, Palette.muted)
            } else {
                add(tree.displayText(child, limit: 50).text, Self.color(for: c.kind))
            }
            shown += 1
            return true
        }
        add(object ? "}" : "]", Palette.muted)
    }

    private static func color(for kind: JSONTree.Kind) -> NSColor {
        kind == .string ? Palette.Syntax.string : Palette.Syntax.constant
    }

    private static func oneLine(_ string: String, limit: Int) -> String {
        var s = string.count > limit ? String(string.prefix(limit)) + "…" : string
        if s.contains(where: { $0.isNewline || $0 == "\t" }) {
            s = s.replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\t", with: "\\t")
        }
        return s
    }

    // MARK: - Mouse and keyboard

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let tree, let row = row(at: convert(event.locationInWindow, from: nil)) else { return }
        let node = Int(rows[row])
        select(node, scroll: .none)
        let n = tree.nodes[node]
        if event.clickCount == 1, n.isContainer, n.count > 0 {
            setCollapsed(node, !collapsed[node], recursive: event.modifierFlags.contains(.option))
        } else if event.clickCount == 2, !n.isContainer {
            onShowValue?(node)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let row = row(at: convert(event.locationInWindow, from: nil)) else { return nil }
        let node = Int(rows[row])
        select(node, scroll: .none)
        return menuProvider?(node)
    }

    override func keyDown(with event: NSEvent) {
        guard let tree, !rows.isEmpty else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let option = flags.contains(.option)
        let command = flags.contains(.command)

        if let key = event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
            let page = max(1, Int(visibleRect.height / rowHeight) - 1)
            switch key {
            case NSUpArrowFunctionKey: return command ? select(Int(rows[0])) : moveSelection(by: -1)
            case NSDownArrowFunctionKey: return command ? select(Int(rows[rows.count - 1])) : moveSelection(by: 1)
            case NSPageUpFunctionKey: return moveSelection(by: -page)
            case NSPageDownFunctionKey: return moveSelection(by: page)
            case NSHomeFunctionKey: return select(Int(rows[0]))
            case NSEndFunctionKey: return select(Int(rows[rows.count - 1]))
            case NSLeftArrowFunctionKey:
                guard let node = selection else { return moveSelection(by: 1) }
                let n = tree.nodes[node]
                if option, n.isContainer { return setCollapsed(node, true, recursive: true) }
                if n.isContainer, n.count > 0, !collapsed[node] { return setCollapsed(node, true) }
                let parent = Int(n.parent)
                if parent != tree.root, parent > 0 { select(parent) }
                return
            case NSRightArrowFunctionKey:
                guard let node = selection else { return moveSelection(by: 1) }
                let n = tree.nodes[node]
                guard n.isContainer, n.count > 0 else { return }
                if option { return setCollapsed(node, false, recursive: true) }
                return collapsed[node] ? setCollapsed(node, false) : select(node + 1)
            default: break
            }
        }

        if flags.intersection([.command, .control]).isEmpty, let chars = event.characters {
            if event.keyCode == 53 { return onCancel?() ?? () }
            if chars == " " { return selection.map { onShowValue?($0) } ?? () }
            if chars == "\r", let node = selection {
                return setCollapsed(node, !collapsed[node], recursive: option)
            }
            if let scalar = chars.unicodeScalars.first, scalar.value >= 0x20, scalar.value != 0x7F,
               !(0xF700...0xF8FF).contains(scalar.value) {
                return onTypeToFilter?(chars) ?? ()
            }
        }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        guard let tree, let node = selection else { return NSSound.beep() }
        let text = tree.nodes[node].isContainer ? tree.json(of: node).text : tree.scalarText(node)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // The selection is drawn in the inactive color while the window isn't key.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyStateChanged), name: name, object: window)
        }
        updateFrame()
    }

    @objc private func keyStateChanged() {
        if let selection, let rect = rect(of: selection) { setNeedsDisplay(rect) }
    }
}
