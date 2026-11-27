import Foundation

/// Calls `onChange` whenever the file at a path changes — however that happens. Editors write in
/// place, save atomically by renaming a new file over the old one, or move the old one aside first
/// (vim's backups, sync tools); `git checkout` can delete a file and bring it back a moment later.
///
/// So the watcher follows the *path*, not the open file: it watches the file and its folder, and
/// after any event compares the file's identity, size and modification date with what it last saw.
/// `check()` can also be called directly, e.g. when the window comes to the front, to catch
/// changes the kernel doesn't report (network volumes).
final class FileWatcher {
    private let path: String
    private let onChange: () -> Void
    private var fileSource: DispatchSourceFileSystemObject?
    private var folderSource: DispatchSourceFileSystemObject?
    private var stamp: Stamp?
    private var pendingCheck: DispatchWorkItem?

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: timespec

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.device == b.device && a.inode == b.inode && a.size == b.size
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }

        func isSameFile(as other: Stamp?) -> Bool {
            other.map { $0.device == device && $0.inode == inode } ?? false
        }

        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec
        }
    }

    init(url: URL, onChange: @escaping () -> Void) {
        path = url.path
        self.onChange = onChange
        stamp = Stamp(path: path)
        folderSource = Self.source(for: url.deletingLastPathComponent().path, events: [.write]) { [weak self] in
            self?.scheduleCheck()
        }
        watchFile()
    }

    deinit {
        pendingCheck?.cancel()
        fileSource?.cancel()
        folderSource?.cancel()
    }

    /// Compares the file with what was last seen, and reports a change if there is one.
    func check() {
        pendingCheck?.cancel()
        pendingCheck = nil
        let current = Stamp(path: path)
        // Replaced, or back after being deleted: the open descriptor points at the old file.
        if let current, fileSource == nil || !current.isSameFile(as: stamp) { watchFile() }
        guard current != stamp else { return }
        stamp = current
        if current != nil { onChange() }
    }

    private func watchFile() {
        fileSource?.cancel()
        fileSource = Self.source(for: path, events: [.write, .extend, .attrib, .delete, .rename, .revoke]) { [weak self] in
            self?.scheduleCheck()
        }
    }

    /// An atomic save is a burst of several events; check once, right after it settles.
    private func scheduleCheck() {
        pendingCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in self?.check() }
        pendingCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: check)
    }

    private static func source(for path: String, events: DispatchSource.FileSystemEvent,
                               handler: @escaping () -> Void) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: events, queue: .main)
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(fd) }
        source.resume()
        return source
    }
}
