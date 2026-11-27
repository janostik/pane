// Makes /Applications/Pane.app the default app for Markdown, JSON and JSON Lines files.
// Usage: swift scripts/set-default.swift
import AppKit
import UniformTypeIdentifiers

let app = URL(fileURLWithPath: "/Applications/Pane.app")
let group = DispatchGroup()
for id in ["net.daringfireball.markdown", "public.json", "com.janostik.pane.json-lines"] {
    guard let type = UTType(id) else { continue }
    group.enter()
    NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) { error in
        print(id, error.map { "failed: \($0.localizedDescription)" } ?? "→ Pane")
        group.leave()
    }
}
group.wait()
