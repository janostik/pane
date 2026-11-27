import AppKit

/// A document window: no toolbar, the file name centered in the title bar, the content edge to edge.
class DocumentWindowController: NSWindowController, NSMenuItemValidation {
    private let titleLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = .titleBarFont(ofSize: 0)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = .center
        return label
    }()

    init(content: NSView, fullSizeContent: Bool, autosaveName: String) {
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        if fullSizeContent { style.insert(.fullSizeContentView) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 960),
                              styleMask: style, backing: .buffered, defer: false)
        window.tabbingMode = .disallowed
        window.backgroundColor = Palette.background
        window.contentView = content
        window.minSize = NSSize(width: 360, height: 240)
        // macOS 26+ left-aligns titles; draw our own centered one instead.
        window.titleVisibility = .hidden
        if let close = window.standardWindowButton(.closeButton), let titlebar = close.superview {
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titlebar.addSubview(titleLabel)
            NSLayoutConstraint.activate([
                titleLabel.centerXAnchor.constraint(equalTo: titlebar.centerXAnchor),
                titleLabel.centerYAnchor.constraint(equalTo: close.centerYAnchor),
                titleLabel.widthAnchor.constraint(lessThanOrEqualTo: titlebar.widthAnchor, constant: -180),
            ])
        }
        super.init(window: window)
        shouldCascadeWindows = true
        windowFrameAutosaveName = autosaveName
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func windowDidLoad() {
        super.windowDidLoad()
        window?.center()
    }

    override func synchronizeWindowTitleWithDocumentName() {
        super.synchronizeWindowTitleWithDocumentName()
        titleLabel.stringValue = window?.title ?? ""
    }

    /// Debug aid: writes the window's content to a PNG (works without screen-recording permission).
    func snapshot(to path: String) {
        guard let view = window?.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// The file on disk; nil for piped input and the clipboard, which only exist in Pane.
    private var realFileURL: URL? {
        guard let document = document as? ViewerDocument, !document.isTemporary else { return nil }
        return document.fileURL
    }

    /// ⇧⌘R: a Finder window on the file's folder, with the file selected.
    @objc func showInFinder(_ sender: Any?) {
        guard let url = realFileURL else { return NSSound.beep() }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// ⌥⌘R: opens the file's folder — in Finder, or whatever app opens folders.
    @objc func openEnclosingFolder(_ sender: Any?) {
        guard let url = realFileURL else { return NSSound.beep() }
        NSWorkspace.shared.open(url.deletingLastPathComponent())
    }

    /// ⌥⇧⌘C: the file's full path, for the terminal or a chat.
    @objc func copyFilePath(_ sender: Any?) {
        guard let url = realFileURL else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(showInFinder(_:)), #selector(openEnclosingFolder(_:)), #selector(copyFilePath(_:)):
            return realFileURL != nil
        default:
            return true
        }
    }
}

final class MarkdownWindowController: DocumentWindowController {
    let viewer: MarkdownViewer

    init() {
        let viewer = MarkdownViewer()
        self.viewer = viewer
        super.init(content: viewer.scrollView, fullSizeContent: true, autosaveName: "MarkdownWindow")
        guard let window else { return }
        // The title bar only shows a divider once content scrolls beneath it.
        window.titlebarSeparatorStyle = .automatic
        // Known up front, so the first frame is already scrolled to the top below the title bar.
        viewer.scrollView.automaticallyAdjustsContentInsets = false
        viewer.scrollView.contentInsets.top = window.frame.height - window.contentLayoutRect.height
        viewer.textView.onFirstDraw = { Trace.firstDraw() }
        viewer.onOpenURL = { DocumentController.open(link: $0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        // Becoming first responder scrolls the text view's insertion point into view, ignoring the
        // title bar inset; start at the real top instead.
        viewer.scrollToTop()
    }
}

final class JSONWindowController: DocumentWindowController {
    let viewer: JSONViewer

    init() {
        let viewer = JSONViewer()
        self.viewer = viewer
        super.init(content: viewer, fullSizeContent: false, autosaveName: "JSONWindow")
        // The title bar takes the document's background.
        window?.titlebarAppearsTransparent = true
        window?.titlebarSeparatorStyle = .none
        viewer.outline.onFirstDraw = { Trace.firstDraw() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeFirstResponder(viewer.outline)
    }
}
