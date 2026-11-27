import Cocoa
import Quartz

/// Finder's space-bar preview, drawn natively with the same viewers and settings as the app.
final class PreviewViewController: NSViewController, QLPreviewingController {
    /// Owns the Markdown view (it's the text view's delegate) for as long as the preview is shown.
    private var markdown: MarkdownViewer?

    override func loadView() {
        view = NSView()
        preferredContentSize = NSSize(width: 860, height: 1000)
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            handler(error)
            return
        }
        view.appearance = Preferences.theme.appearance
        let content: NSView
        switch FileKind.declared(by: url) ?? FileKind.sniff(data.prefix(4096)) {
        case .json:
            let viewer = JSONViewer()
            viewer.show(JSONTree.load(data), source: data, fontFamily: Preferences.fontFamily, zoom: Preferences.zoom)
            content = viewer
        case .markdown:
            let viewer = MarkdownViewer()
            viewer.currentFilePath = url.path
            viewer.onOpenURL = { NSWorkspace.shared.open($0) }
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .windowsCP1252)
                ?? String(decoding: data, as: UTF8.self)
            viewer.show(markdown: text, directory: url.deletingLastPathComponent(),
                        fontFamily: Preferences.fontFamily, zoom: Preferences.zoom)
            markdown = viewer
            content = viewer.scrollView
        }
        content.frame = view.bounds
        content.autoresizingMask = [.width, .height]
        view.subviews.forEach { $0.removeFromSuperview() }
        view.addSubview(content)
        markdown?.scrollToTop()
        handler(nil)
    }
}
