import AppKit

/// A read-only Markdown document.
final class MarkdownDocument: ViewerDocument {
    private(set) var text = ""
    private var viewer: MarkdownViewer? {
        (windowControllers.first as? MarkdownWindowController)?.viewer
    }

    override func read(from data: Data, ofType typeName: String) throws {
        text = Self.decode(data)
        Trace.mark("document-read")
    }

    override func makeWindowControllers() {
        let controller = MarkdownWindowController()
        addWindowController(controller)
        if isTemporary { controller.window?.isRestorable = false }
        controller.viewer.currentFilePath = fileURL?.path
        controller.viewer.show(markdown: text, directory: isTemporary ? nil : fileURL?.deletingLastPathComponent(),
                               fontFamily: Preferences.fontFamily, zoom: Preferences.zoom)
        controller.viewer.scrollToTop()
        startWatching()
        Trace.mark("window-ready")
        if let path = ProcessInfo.processInfo.environment["PANE_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { controller.snapshot(to: path) }
        }
    }

    override func applyPreferences() {
        viewer?.update(fontFamily: Preferences.fontFamily, zoom: Preferences.zoom)
    }

    override func fileDidChange() {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return }
        let text = Self.decode(data)
        guard text != self.text else { return }
        self.text = text
        viewer?.currentFilePath = url.path
        viewer?.show(markdown: text, directory: isTemporary ? nil : url.deletingLastPathComponent(),
                     fontFamily: Preferences.fontFamily, zoom: Preferences.zoom)
    }
}
