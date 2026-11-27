import AppKit

/// A JSON document on screen: the tree, a filter bar (⌘F, or just start typing), and a status bar
/// with the selected value's path. Used by both the app's windows and Quick Look.
final class JSONViewer: NSView, NSSearchFieldDelegate, NSMenuItemValidation {
    let outline = JSONOutlineView()
    let scrollView = NSScrollView()
    /// Opens a string value as a document of its own; nil hides the command (Quick Look).
    var onOpenJSON: ((String) -> Void)?

    private let filterBar = NSView()
    private let searchField = NSSearchField()
    private let countLabel = NSTextField(labelWithString: "")
    private let statusBar = NSView()
    private let pathLabel = NSTextField(labelWithString: "")
    private let infoLabel = NSTextField(labelWithString: "")
    private let errorView = NSScrollView()
    private let errorText = NSTextView()
    private var tree: JSONTree?
    private var byteCount = 0
    private var bodyFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var fontFamily = ""
    private var zoom: Double = 0
    private let filterQueue = DispatchQueue(label: "pane.filter", qos: .userInitiated)
    private let generation = Generation()
    private var popover: NSPopover?

    static let baseSize: CGFloat = 13
    /// Smaller documents are filtered on every keystroke without leaving the main thread.
    private static let synchronousFilterLimit = 200_000

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = nil

        outline.autoresizingMask = [.width]
        scrollView.documentView = outline
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Palette.background
        outline.onTypeToFilter = { [weak self] text in self?.beginFilter(typing: text) }
        outline.onShowValue = { [weak self] node in self?.showValue(of: node) }
        outline.onCancel = { [weak self] in self?.endFilter() }
        outline.onSelectionChange = { [weak self] in self?.updateStatus() }
        outline.menuProvider = { [weak self] node in self?.contextMenu(for: node) }

        searchField.placeholderString = "Filter values · .key · .key.sub · .key* · [0] · .key value"
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.focusRingType = .none
        searchField.nextKeyView = outline
        countLabel.textColor = Palette.muted
        countLabel.alignment = .right
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        pathLabel.textColor = Palette.muted
        pathLabel.lineBreakMode = .byTruncatingHead
        pathLabel.isSelectable = true
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        infoLabel.textColor = Palette.muted
        infoLabel.alignment = .right
        infoLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        errorText.isEditable = false
        errorText.drawsBackground = true
        errorText.backgroundColor = Palette.background
        errorText.textContainerInset = NSSize(width: 28, height: 28)
        errorText.autoresizingMask = [.width]
        errorView.documentView = errorText
        errorView.hasVerticalScroller = true
        errorView.drawsBackground = true
        errorView.backgroundColor = Palette.background
        errorView.isHidden = true

        layout(bar: filterBar, [searchField, countLabel], border: .bottom, height: 36)
        layout(bar: statusBar, [pathLabel, infoLabel], border: .top, height: 24)
        filterBar.isHidden = true

        let stack = NSStackView(views: [filterBar, scrollView, errorView, statusBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ] + stack.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)
        errorView.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private enum Edge { case top, bottom }

    private func layout(bar: NSView, _ views: [NSView], border edge: Edge, height: CGFloat) {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Palette.border
        let row = NSStackView(views: views)
        row.spacing = 12
        row.alignment = .centerY
        for view in [line, row] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: height),
            line.heightAnchor.constraint(equalToConstant: 1),
            line.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            edge == .top ? line.topAnchor.constraint(equalTo: bar.topAnchor) : line.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: bar.centerYAnchor, constant: edge == .top ? 0.5 : -0.5),
        ])
    }

    // MARK: - Content

    /// Shows a parsed document, or why it couldn't be parsed. A reload keeps the filter, the
    /// scroll position and — when the structure is unchanged — what was collapsed and selected.
    func show(_ content: Result<JSONTree, JSONParseError>, source: Data, fontFamily: String, zoom: Double, reload: Bool = false) {
        byteCount = source.count
        update(fontFamily: fontFamily, zoom: zoom)
        switch content {
        case .success(let tree):
            let origin = scrollView.contentView.bounds.origin
            self.tree = tree
            errorView.isHidden = true
            scrollView.isHidden = false
            outline.show(tree, keepingState: reload)
            if !searchField.stringValue.isEmpty { searchChanged() }
            if reload {
                scrollView.contentView.scroll(to: origin)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        case .failure(let error):
            tree = nil
            showError(error, source: source)
        }
        updateStatus()
    }

    func update(fontFamily: String, zoom: Double) {
        guard fontFamily != self.fontFamily || zoom != self.zoom else { return }
        self.fontFamily = fontFamily
        self.zoom = zoom
        bodyFont = Fonts.body(fontFamily, size: (Self.baseSize * zoom).rounded())
        outline.setFont(bodyFont)
        let small = Fonts.body(fontFamily, size: 11)
        pathLabel.font = small
        infoLabel.font = small
        countLabel.font = small
        searchField.font = Fonts.body(fontFamily, size: 12)
    }

    private func showError(_ error: JSONParseError, source: Data) {
        scrollView.isHidden = true
        errorView.isHidden = false
        let size = bodyFont.pointSize
        let text = NSMutableAttributedString()
        func add(_ string: String, _ font: NSFont, _ color: NSColor) {
            text.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]))
        }
        add("Not valid JSON\n\n", Fonts.body(fontFamily, size: size * 1.4), Palette.text)
        add("\(error.message) — line \(error.line), column \(error.column)\n\n", bodyFont, Palette.error)

        // The offending line, clipped to a window around the error so huge minified lines stay short.
        let bytes = [UInt8](source)
        let offset = min(error.offset, bytes.count)
        var start = offset
        while start > 0, bytes[start - 1] != 0x0A, offset - start < 60 { start -= 1 }
        var end = offset
        while end < bytes.count, bytes[end] != 0x0A, bytes[end] != 0x0D, end - offset < 60 { end += 1 }
        let before = String(decoding: bytes[start..<offset], as: UTF8.self).replacingOccurrences(of: "\t", with: " ")
        let after = String(decoding: bytes[offset..<end], as: UTF8.self).replacingOccurrences(of: "\t", with: " ")
        let prefix = (start > 0 && bytes[start - 1] != 0x0A) ? "…" : ""
        add(prefix + before + after + "\n", bodyFont, Palette.text)
        add(String(repeating: " ", count: (prefix + before).count) + "^", bodyFont, Palette.error)
        errorText.textStorage?.setAttributedString(text)
    }

    // MARK: - Filter

    @objc func showFilter(_ sender: Any?) {
        guard tree != nil else { return NSSound.beep() }
        filterBar.isHidden = false
        window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    @objc func findNext(_ sender: Any?) { outline.selectMatch(forward: true) }
    @objc func findPrevious(_ sender: Any?) { outline.selectMatch(forward: false) }

    /// Typing in the tree starts a filter with what was typed (`/` just opens the bar, as in less).
    private func beginFilter(typing text: String) {
        guard tree != nil else { return }
        let wasHidden = filterBar.isHidden
        filterBar.isHidden = false
        if wasHidden { searchField.stringValue = "" }
        if text != "/" || !wasHidden { searchField.stringValue += text }
        window?.makeFirstResponder(searchField)
        let length = (searchField.stringValue as NSString).length
        searchField.currentEditor()?.selectedRange = NSRange(location: length, length: 0)
        searchChanged()
    }

    private func endFilter() {
        guard !filterBar.isHidden || !searchField.stringValue.isEmpty else { return }
        searchField.stringValue = ""
        searchChanged()
        filterBar.isHidden = true
        window?.makeFirstResponder(outline)
    }

    @objc private func searchChanged() {
        let token = generation.next()
        guard let tree else { return }
        let query: JSONQuery
        do {
            query = try JSONQuery(searchField.stringValue)
        } catch let error as JSONQuery.SyntaxError {
            // Keep showing the last good result while the query is half-typed.
            setCount(error.message, color: Palette.error)
            return
        } catch {
            return
        }
        guard !query.isEmpty else {
            outline.setFilter(nil)
            setCount("", color: Palette.muted)
            return
        }
        if tree.nodes.count <= Self.synchronousFilterLimit {
            if let result = JSONFilter.run(query, on: tree) { apply(result) }
            return
        }
        setCount("Filtering…", color: Palette.muted)
        let generation = generation
        filterQueue.async { [weak self] in
            let result = JSONFilter.run(query, on: tree, isCancelled: { !generation.isCurrent(token) })
            DispatchQueue.main.async {
                guard let self, let result, generation.isCurrent(token) else { return }
                self.apply(result)
            }
        }
    }

    private func apply(_ result: JSONFilterResult) {
        outline.setFilter(result)
        let count = result.matches.count
        // Say so when a name in the path matched only by its beginning.
        let kind = result.partial ? "partial " : ""
        setCount(count == 0 ? "No matches" : count == 1 ? "1 \(kind)match" : "\(count.formatted()) \(kind)matches",
                 color: count == 0 ? Palette.error : Palette.muted)
    }

    private func setCount(_ text: String, color: NSColor) {
        countLabel.stringValue = text
        countLabel.textColor = color
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(cancelOperation(_:)):
            endFilter()
        case #selector(insertNewline(_:)):
            outline.selectMatch(forward: !(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
        case #selector(moveDown(_:)), #selector(insertTab(_:)):
            window?.makeFirstResponder(outline)
            if outline.selection == nil { outline.select(outline.rows.first.map(Int.init)) }
        default:
            return false
        }
        return true
    }

    // MARK: - Status bar

    private func updateStatus() {
        guard let tree else {
            pathLabel.stringValue = ""
            infoLabel.stringValue = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
            return
        }
        guard let node = outline.selection else {
            pathLabel.stringValue = ""
            let values = tree.nodes.count - (tree.root == 0 ? 1 : 2)
            let size = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
            infoLabel.stringValue = "\(values.formatted()) values · \(size)"
            return
        }
        pathLabel.stringValue = tree.path(of: node)
        let n = tree.nodes[node]
        switch n.kind {
        case .object: infoLabel.stringValue = n.count == 1 ? "1 key" : "\(Int(n.count).formatted()) keys"
        case .array: infoLabel.stringValue = n.count == 1 ? "1 item" : "\(Int(n.count).formatted()) items"
        case .string:
            infoLabel.stringValue = n.length < 100_000
                ? "string · \(tree.scalarText(node).count.formatted()) characters"
                : "string · " + ByteCountFormatter.string(fromByteCount: Int64(n.length), countStyle: .file)
        case .number: infoLabel.stringValue = "number"
        case .bool: infoLabel.stringValue = "boolean"
        case .null: infoLabel.stringValue = "null"
        }
    }

    // MARK: - Commands

    private func contextMenu(for node: Int) -> NSMenu? {
        guard let tree else { return nil }
        let n = tree.nodes[node]
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, target: AnyObject? = nil) {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = target ?? self
        }
        add("Copy Value", #selector(JSONOutlineView.copy(_:)), target: outline)
        if tree.key(node) != nil { add("Copy Key", #selector(copyKey(_:))) }
        add("Copy Path", #selector(copyPath(_:)))
        menu.addItem(.separator())
        add("Show Value", #selector(showValue(_:)))
        if onOpenJSON != nil, looksLikeJSON(node) { add("Open String as JSON", #selector(openAsJSON(_:))) }
        add("Filter Similar", #selector(filterSimilar(_:)))
        if n.isContainer, n.count > 0 {
            menu.addItem(.separator())
            add("Expand All Inside", #selector(expandSelectedRecursively(_:)))
            add("Collapse All Inside", #selector(collapseSelectedRecursively(_:)))
        }
        return menu
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copyKey(_:)): return outline.selection.flatMap { tree?.key($0) } != nil
        case #selector(copyPath(_:)), #selector(showValue(_:)), #selector(filterSimilar(_:)):
            return outline.selection != nil
        case #selector(openAsJSON(_:)): return outline.selection.map(looksLikeJSON) ?? false
        case #selector(findNext(_:)), #selector(findPrevious(_:)): return outline.filter != nil
        case #selector(expandSelectedRecursively(_:)), #selector(collapseSelectedRecursively(_:)):
            return outline.selection.map { tree?.nodes[$0].isContainer ?? false } ?? false
        default: return tree != nil
        }
    }

    private func looksLikeJSON(_ node: Int) -> Bool {
        guard let tree, tree.nodes[node].kind == .string else { return false }
        let start = tree.scalarText(node).drop(while: \.isWhitespace).first
        return start == "{" || start == "["
    }

    private func copyString(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    @objc func copyPath(_ sender: Any?) {
        guard let tree, let node = outline.selection else { return }
        copyString(tree.path(of: node))
    }

    @objc func copyKey(_ sender: Any?) {
        guard let tree, let node = outline.selection, let key = tree.key(node) else { return }
        copyString(key)
    }

    /// Filters to the selected field across all array elements: `.users[3].name` → `.users[].name`.
    @objc func filterSimilar(_ sender: Any?) {
        guard let tree, let node = outline.selection else { return }
        let path = tree.path(of: node, generic: true)
        guard path != "." else { return NSSound.beep() }
        filterBar.isHidden = false
        searchField.stringValue = path
        window?.makeFirstResponder(searchField)
        searchChanged()
    }

    @objc func openAsJSON(_ sender: Any?) {
        guard let tree, let node = outline.selection else { return }
        onOpenJSON?(tree.scalarText(node))
    }

    @objc func expandAll(_ sender: Any?) { outline.expand(toLevel: .max) }
    @objc func collapseAll(_ sender: Any?) { outline.expand(toLevel: 1) }
    /// The menu item's tag is the level.
    @objc func expandToLevel(_ sender: NSMenuItem) { outline.expand(toLevel: sender.tag) }

    @objc func expandSelectedRecursively(_ sender: Any?) {
        if let node = outline.selection { outline.setCollapsed(node, false, recursive: true) }
    }

    @objc func collapseSelectedRecursively(_ sender: Any?) {
        if let node = outline.selection { outline.setCollapsed(node, true, recursive: true) }
    }

    // MARK: - Value inspector

    @objc func showValue(_ sender: Any?) {
        if let node = outline.selection { showValue(of: node) }
    }

    /// The whole value in a popover: strings decoded and wrapped (pretty-printed when they hold
    /// JSON), containers as indented JSON.
    private func showValue(of node: Int) {
        guard let tree, let rect = outline.rect(of: node) else { return }
        if let popover, popover.isShown {
            popover.close()
            return
        }
        let limit = 4_000_000
        var text: String
        if tree.nodes[node].isContainer {
            text = tree.json(of: node, limit: limit).text
        } else {
            text = tree.scalarText(node)
            if text.utf8.count > limit { text = String(text.prefix(limit)) + "\n…" }
            if looksLikeJSON(node), case .success(let inner) = JSONTree.load(Data(text.utf8)) {
                text = inner.json(of: inner.root, limit: limit).text
            }
        }

        let width: CGFloat = 620
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: Fonts.body(fontFamily, size: max(11, bodyFont.pointSize - 1)), .foregroundColor: Palette.text,
        ]))
        var height: CGFloat = 480
        if text.utf8.count < 50_000, let layout = textView.layoutManager, let container = textView.textContainer {
            layout.ensureLayout(for: container)
            height = min(480, max(36, ceil(layout.usedRect(for: container).height) + 20))
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let controller = NSViewController()
        controller.view = scroll
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = scroll.frame.size
        let visible = rect.intersection(outline.visibleRect)
        let anchor = NSRect(x: visible.minX + 40, y: visible.minY, width: min(200, visible.width), height: visible.height)
        popover.show(relativeTo: anchor, of: outline, preferredEdge: .maxY)
        window?.makeFirstResponder(textView)
        self.popover = popover
    }
}

/// Lets a background filter notice that a newer query superseded it.
private final class Generation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    func isCurrent(_ token: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == token
    }
}
