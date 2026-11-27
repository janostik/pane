import AppKit

/// A read-only JSON (or JSON Lines) document.
final class JSONDocument: ViewerDocument {
    private var source = Data()
    private var content: Result<JSONTree, JSONParseError> = .failure(JSONParseError(message: "", offset: 0, line: 1, column: 1))
    private let reloadQueue = DispatchQueue(label: "pane.reload", qos: .userInitiated)
    private var viewer: JSONViewer? {
        (windowControllers.first as? JSONWindowController)?.viewer
    }

    // Parse off the main thread, so several files open in parallel.
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool { true }

    override func read(from data: Data, ofType typeName: String) throws {
        source = data
        content = JSONTree.load(data)
        Trace.mark("document-read")
    }

    override func makeWindowControllers() {
        let controller = JSONWindowController()
        addWindowController(controller)
        // Piped input is deleted with its window, so there would be nothing to restore.
        if isTemporary { controller.window?.isRestorable = false }
        controller.viewer.onOpenJSON = { TemporaryFiles.open(Data($0.utf8), named: "String.json") }
        controller.viewer.show(content, source: source, fontFamily: Preferences.fontFamily, zoom: Preferences.zoom)
        startWatching()
        Trace.mark("window-ready")
        if let path = ProcessInfo.processInfo.environment["PANE_SNAPSHOT"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { controller.snapshot(to: path) }
        }
    }

    override func applyPreferences() {
        viewer?.update(fontFamily: Preferences.fontFamily, zoom: Preferences.zoom)
    }

    override func fileDidChange() {
        guard let url = fileURL else { return }
        reloadQueue.async { [weak self] in
            guard let data = try? Data(contentsOf: url) else { return }
            DispatchQueue.main.async {
                guard let self, data != self.source else { return }
                // Parsing a large file takes a moment; do it off the main thread too.
                self.reloadQueue.async {
                    let content = JSONTree.load(data)
                    DispatchQueue.main.async {
                        self.source = data
                        self.content = content
                        self.viewer?.show(content, source: data, fontFamily: Preferences.fontFamily,
                                          zoom: Preferences.zoom, reload: true)
                    }
                }
            }
        }
    }
}
