import Foundation
import UniformTypeIdentifiers

/// What Pane can show, and how it decides which viewer a file gets.
enum FileKind {
    case markdown, json

    static let markdownType = "net.daringfireball.markdown"
    static let jsonType = UTType.json.identifier
    static let jsonLinesType = "com.janostik.pane.json-lines"

    /// The document type registered in Info.plist for this kind.
    var typeIdentifier: String {
        switch self {
        case .markdown: Self.markdownType
        case .json: Self.jsonType
        }
    }

    /// The kind its file type says, or nil for anything else (plain text, no extension, …).
    static func declared(by url: URL) -> FileKind? {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        guard let type else { return nil }
        if let markdown = UTType(markdownType), type.conforms(to: markdown) { return .markdown }
        if type.conforms(to: .json) { return .json }
        if let lines = UTType(jsonLinesType), type.conforms(to: lines) { return .json }
        if ["jsonl", "ndjson", "json5", "geojson"].contains(url.pathExtension.lowercased()) { return .json }
        return nil
    }

    /// The declared kind, or a guess from the first bytes: piped input, the clipboard, `.txt`.
    static func of(_ url: URL) -> FileKind {
        if let kind = declared(by: url) { return kind }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .markdown }
        defer { try? handle.close() }
        return sniff((try? handle.read(upToCount: 4096)) ?? Data())
    }

    /// JSON starts with `{`, or with `[` followed by a value — `[link](…)` is Markdown.
    static func sniff(_ data: Data) -> FileKind {
        var bytes = data.drop(while: { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 })
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        guard let first = bytes.first else { return .markdown }
        if first == UInt8(ascii: "{") { return .json }
        guard first == UInt8(ascii: "[") else { return .markdown }
        let next = bytes.dropFirst().first(where: { $0 != 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 })
        guard let next else { return .json }
        return "{[]\"-0123456789tfn".utf8.contains(next) ? .json : .markdown
    }
}
