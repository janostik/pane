import AppKit

/// What every Pane document has in common: it is read-only, it follows its file on disk, and it
/// may be a temporary file (piped input, the clipboard) that is deleted with its window.
class ViewerDocument: NSDocument {
    private var watcher: FileWatcher?

    override class var autosavesInPlace: Bool { false }

    override func data(ofType typeName: String) throws -> Data {
        throw CocoaError(.fileWriteNoPermission)
    }

    /// Called when the theme, font or zoom changed.
    func applyPreferences() {}

    /// Called on the main thread when the file on disk changed; re-read it from `fileURL`.
    func fileDidChange() {}

    var isTemporary: Bool { fileURL.map(TemporaryFiles.contains) ?? false }

    func startWatching() {
        guard let url = fileURL else { return }
        watcher = FileWatcher(url: url) { [weak self] in self?.fileDidChange() }
    }

    /// Catches changes the kernel didn't report; called when the window comes to the front.
    func checkForChanges() {
        watcher?.check()
    }

    // Live reload is handled by the watcher; NSDocument's own handling would offer to revert.
    override func presentedItemDidChange() {}

    /// NSDocument follows a moved file. That's right for a rename in Finder, but editors that save
    /// by moving the old file aside (vim's `file~`) would leave the window showing the backup:
    /// when a file reappears at the old path, stay with the path.
    override func presentedItemDidMove(to newURL: URL) {
        let oldURL = fileURL
        super.presentedItemDidMove(to: newURL)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, let oldURL, self.fileURL != oldURL,
                  FileManager.default.fileExists(atPath: oldURL.path) else { return }
            self.fileURL = oldURL
            self.fileDidChange()
        }
    }

    override var fileURL: URL? {
        didSet {
            guard oldValue != nil, oldValue != fileURL else { return }
            if Thread.isMainThread { startWatching() } else { DispatchQueue.main.async { self.startWatching() } }
        }
    }

    /// Piped input shows as "stdin", not as the temporary file's name.
    override var displayName: String! {
        get {
            guard let url = fileURL, TemporaryFiles.contains(url) else { return super.displayName }
            return url.deletingPathExtension().lastPathComponent
        }
        set { super.displayName = newValue }
    }

    override func close() {
        let url = fileURL
        watcher = nil
        super.close()
        if let url, TemporaryFiles.contains(url) {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    /// Text files are almost always UTF-8; fall back gracefully for the odd legacy file.
    static func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
    }
}

/// Picks the viewer for each file, and never lists temporary files under Open Recent.
final class DocumentController: NSDocumentController {
    /// `.md` and `.json` go by their extension; anything else (piped input, `.txt`, no extension)
    /// is sniffed: JSON if it looks like JSON, Markdown otherwise.
    override func typeForContents(of url: URL) throws -> String {
        FileKind.of(url).typeIdentifier
    }

    override func noteNewRecentDocumentURL(_ url: URL) {
        guard !TemporaryFiles.contains(url) else { return }
        super.noteNewRecentDocumentURL(url)
    }

    /// Opens a link in Pane when Pane can show it, and in its default app otherwise.
    static func open(link url: URL) {
        if url.isFileURL, FileKind.declared(by: url) != nil {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Text that isn't a file yet — standard input from the `pane` command, the clipboard, a string
/// value — is written to `$TMPDIR/pane/<random>/<name>`, opened, and deleted with its window.
enum TemporaryFiles {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pane", isDirectory: true)

    static func contains(_ url: URL) -> Bool {
        url.standardizedFileURL.resolvingSymlinksInPath().path
            .hasPrefix(directory.standardizedFileURL.resolvingSymlinksInPath().path + "/")
    }

    /// Folders left behind by a crash or a forced quit; anything still open is younger than a day.
    static func removeStale() {
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
            for folder in (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < cutoff { try? fm.removeItem(at: folder) }
            }
        }
    }

    static func open(_ data: Data, named name: String) {
        let folder = directory.appendingPathComponent(UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
        let url = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url)
        } catch {
            NSApp.presentError(error)
            return
        }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }
}
