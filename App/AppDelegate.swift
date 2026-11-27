import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var settings = SettingsWindowController()
    // Built at launch: it needs NSApp, which doesn't exist yet when the delegate is created.
    private lazy var menu = MainMenu()
    private var snapshotSignal: DispatchSourceSignal?

    func applicationWillFinishLaunching(_ notification: Notification) {
        Trace.mark("will-finish-launching")
        Preferences.migrateFromPredecessors()
        Fonts.warmUp(fontFamily: Preferences.fontFamily)
        // One file per window — never merge documents into tabs.
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.appearance = Preferences.theme.appearance
        NSApp.mainMenu = menu.root
        NotificationCenter.default.addObserver(self, selector: #selector(defaultsChanged),
                                               name: UserDefaults.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Trace.mark("did-finish-launching")
        // Debug aid: with PANE_SNAPSHOT set, `kill -USR1` snapshots the front window again.
        if let path = ProcessInfo.processInfo.environment["PANE_SNAPSHOT"] {
            signal(SIGUSR1, SIG_IGN)
            snapshotSignal = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
            snapshotSignal?.setEventHandler {
                (NSApp.orderedWindows.first?.windowController as? DocumentWindowController)?.snapshot(to: path)
            }
            snapshotSignal?.resume()
        }
        // Load highlight.js in the background while the first window is on screen.
        SyntaxHighlighter.shared.warmUp()
        TemporaryFiles.removeStale()
        // Launched without a file (e.g. from the Dock): offer one.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if NSDocumentController.shared.documents.isEmpty, NSApp.windows.allSatisfy({ !$0.isVisible }) {
                NSDocumentController.shared.openDocument(nil)
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { NSDocumentController.shared.openDocument(nil) }
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc private func defaultsChanged() {
        NSApp.appearance = Preferences.theme.appearance
        for case let document as ViewerDocument in NSDocumentController.shared.documents {
            document.applyPreferences()
        }
    }

    /// Each kind of document gets its own Edit and View menus, and a window coming to the front
    /// double-checks that its file hasn't changed behind the watcher's back.
    @objc private func windowBecameKey(_ notification: Notification) {
        guard let controller = (notification.object as? NSWindow)?.windowController else { return }
        if controller is JSONWindowController { menu.show(.json) }
        if controller is MarkdownWindowController { menu.show(.markdown) }
        (controller.document as? ViewerDocument)?.checkForChanges()
    }

    @objc func showSettings(_ sender: Any?) {
        settings.showWindow(sender)
    }

    /// Opens whatever text is on the clipboard as a document — JSON if it looks like JSON.
    @objc func openClipboard(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NSSound.beep() }
        let data = Data(text.utf8)
        TemporaryFiles.open(data, named: FileKind.sniff(data) == .json ? "Clipboard.json" : "Clipboard.md")
    }

    @objc func zoomIn(_ sender: Any?) { setZoom(Preferences.zoom + 0.1) }
    @objc func zoomOut(_ sender: Any?) { setZoom(Preferences.zoom - 0.1) }
    @objc func actualSize(_ sender: Any?) { setZoom(1) }

    private func setZoom(_ zoom: Double) {
        Preferences.store.set(min(max(zoom, 0.5), 3), forKey: Preferences.zoomKey)
    }
}

/// The menu bar. Markdown and JSON windows share it, except for the Edit and View menus: the same
/// keys do different things (⌘F finds text in Markdown and filters JSON), so those are swapped.
private final class MainMenu {
    let root = NSMenu()
    private let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    private let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
    private var kind: FileKind?

    init() {
        root.addItem(submenu(appMenu()))
        root.addItem(submenu(fileMenu()))
        root.addItem(editItem)
        root.addItem(viewItem)
        let window = windowMenu()
        root.addItem(submenu(window))
        NSApp.windowsMenu = window
        show(.markdown)
    }

    func show(_ kind: FileKind) {
        guard kind != self.kind else { return }
        self.kind = kind
        editItem.submenu = editMenu(kind)
        viewItem.submenu = viewMenu(kind)
    }

    private func appMenu() -> NSMenu {
        let menu = NSMenu(title: "Pane")
        menu.addItem(withTitle: "About Pane", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide Pane", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        menu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Pane", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o")
        menu.addItem(withTitle: "Open Clipboard", action: #selector(AppDelegate.openClipboard(_:)), keyEquivalent: "V")
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)), keyEquivalent: "")
        // Lets NSDocumentController manage this menu's items.
        recent.perform(NSSelectorFromString("_setMenuName:"), with: "NSRecentDocumentsMenu")
        menu.addItem(submenu(recent))
        menu.addItem(.separator())
        menu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show in Finder", action: #selector(DocumentWindowController.showInFinder(_:)), keyEquivalent: "R")
        menu.addItem(withTitle: "Open Enclosing Folder", action: #selector(DocumentWindowController.openEnclosingFolder(_:)), keyEquivalent: "r")
            .keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: "Copy File Path", action: #selector(DocumentWindowController.copyFilePath(_:)), keyEquivalent: "C")
            .keyEquivalentModifierMask = [.command, .option, .shift]
        return menu
    }

    private func editMenu(_ kind: FileKind) -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        if kind == .json {
            menu.addItem(withTitle: "Copy Path", action: #selector(JSONViewer.copyPath(_:)), keyEquivalent: "c")
                .keyEquivalentModifierMask = [.command, .option]
            menu.addItem(withTitle: "Copy Key", action: #selector(JSONViewer.copyKey(_:)), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        menu.addItem(.separator())
        let find = NSMenu(title: "Find")
        switch kind {
        case .markdown:
            for (title, key, action) in [("Find…", "f", NSTextFinder.Action.showFindInterface),
                                         ("Find Next", "g", .nextMatch),
                                         ("Find Previous", "G", .previousMatch),
                                         ("Use Selection for Find", "e", .setSearchString)] {
                let item = find.addItem(withTitle: title, action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: key)
                item.tag = action.rawValue
            }
        case .json:
            find.addItem(withTitle: "Filter…", action: #selector(JSONViewer.showFilter(_:)), keyEquivalent: "f")
            find.addItem(withTitle: "Next Match", action: #selector(JSONViewer.findNext(_:)), keyEquivalent: "g")
            find.addItem(withTitle: "Previous Match", action: #selector(JSONViewer.findPrevious(_:)), keyEquivalent: "G")
            find.addItem(withTitle: "Filter Similar", action: #selector(JSONViewer.filterSimilar(_:)), keyEquivalent: "")
        }
        menu.addItem(submenu(find))
        return menu
    }

    private func viewMenu(_ kind: FileKind) -> NSMenu {
        let menu = NSMenu(title: "View")
        if kind == .json {
            menu.addItem(withTitle: "Show Value", action: #selector(JSONViewer.showValue(_:)), keyEquivalent: "y")
            menu.addItem(.separator())
            let arrow = { (key: Int) in String(Character(UnicodeScalar(UInt16(key))!)) }
            menu.addItem(withTitle: "Expand All", action: #selector(JSONViewer.expandAll(_:)), keyEquivalent: arrow(NSRightArrowFunctionKey))
                .keyEquivalentModifierMask = [.command, .option]
            menu.addItem(withTitle: "Collapse All", action: #selector(JSONViewer.collapseAll(_:)), keyEquivalent: arrow(NSLeftArrowFunctionKey))
                .keyEquivalentModifierMask = [.command, .option]
            let levels = NSMenu(title: "Expand to Level")
            for level in 1...5 {
                levels.addItem(withTitle: "\(level)", action: #selector(JSONViewer.expandToLevel(_:)), keyEquivalent: "\(level)").tag = level
            }
            menu.addItem(submenu(levels))
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Actual Size", action: #selector(AppDelegate.actualSize(_:)), keyEquivalent: "0")
        menu.addItem(withTitle: "Zoom In", action: #selector(AppDelegate.zoomIn(_:)), keyEquivalent: "+")
        let zoomInAlias = menu.addItem(withTitle: "Zoom In", action: #selector(AppDelegate.zoomIn(_:)), keyEquivalent: "=")
        zoomInAlias.isHidden = true
        zoomInAlias.allowsKeyEquivalentWhenHidden = true
        menu.addItem(withTitle: "Zoom Out", action: #selector(AppDelegate.zoomOut(_:)), keyEquivalent: "-")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]
        return menu
    }

    private func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        return menu
    }

    private func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
