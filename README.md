# Pane

**A clear pane of glass for your files.** Pane is a minimal, fast viewer for macOS — the Preview you'd want if you lived in Markdown and JSON. Open a file and read it. There's no editor, no sidebar and no tabs: one file per window, drawn natively in [JetBrains Mono](https://www.jetbrains.com/lp/mono/) in GitHub's light and dark colors. You get the same view when you press <kbd>Space</kbd> in Finder.

When the file changes on disk, the window changes with it. It doesn't matter whether your editor, `git checkout` or an AI agent made the change.

<p>
  <img src="docs/markdown-light.png" width="49%" alt="A Markdown document in Pane, light">
  <img src="docs/json-dark.png" width="49%" alt="A JSON document in Pane, dark">
</p>

Pane replaces two earlier apps, [minmd](https://github.com/janostik/minmd) and [minjson](https://github.com/janostik/minjson). It is one app with one Quick Look extension and one `pane` command, and it's built so more formats can be added.

## What it shows

| Format | Extensions | Viewer |
|---|---|---|
| Markdown | `.md` `.markdown` `.mdown` `.mkd` … | GitHub-flavoured: tables, task lists, front matter, images, syntax-highlighted code, [Mermaid](https://mermaid.js.org) diagrams |
| JSON | `.json` `.jsonl` `.ndjson` | A collapsible tree with a real filter, exact numbers and key order. Handles files of hundreds of megabytes |
| Anything else | `.txt`, no extension, piped input, the clipboard | Pane looks at the first bytes: JSON if it looks like JSON, otherwise Markdown |

## Everywhere

- **Viewer only.** Pane never writes to your files.
- **Live reload.** The window follows the file's *path*, not the file that was first opened. It keeps up with writes in place, atomic saves (a new file renamed over the old one), editors that move the old file aside first (vim's `file~`), and a file that is deleted and comes back. Scroll position is kept, and in JSON so are the filter and what was collapsed. When a window comes to the front, Pane also checks the file again, which covers network drives that don't report changes.
- **Get to the file.** <kbd>⇧⌘R</kbd> **Show in Finder** opens the file's folder with the file selected. <kbd>⌥⌘R</kbd> **Open Enclosing Folder** just opens the folder. <kbd>⌥⇧⌘C</kbd> **Copy File Path** copies the full path for the terminal.
- **Quick Look.** Select a file in Finder and press <kbd>Space</kbd>.
- **Pipe from the terminal.** `pbpaste | pane`, `curl -s … | pane`, `gh pr view 42 | pane`. <kbd>⇧⌘V</kbd> opens the clipboard.
- **Two settings** (<kbd>⌘,</kbd>): theme (System / Light / Dark) and font. Quick Look uses the same settings. On first launch, Pane carries over your minmd/minjson settings.
- <kbd>⌘+</kbd> / <kbd>⌘-</kbd> / <kbd>⌘0</kbd> zoom. Links open in your browser; links to Markdown or JSON files open in Pane.

## Markdown

<kbd>⌘F</kbd> finds text, <kbd>⌘G</kbd> / <kbd>⇧⌘G</kbd> go to the next or previous match. Links to `#headings` scroll within the document.

How it stays quick:

- cmark-gfm (via swift-markdown) parses straight into an attributed string. A typical README takes about 4 ms.
- Syntax highlighting (highlight.js in JavaScriptCore) runs off the main thread and colors code blocks right after the first frame.
- Mermaid needs a browser engine, so a hidden WebKit view starts only for documents that contain a diagram, and only after the first frame.
- Images are sized from their headers up front and decoded on a background thread.

## JSON

### Filtering

Press <kbd>⌘F</kbd> or <kbd>/</kbd>, or just start typing.

| Type | Shows |
|---|---|
| `test` | every value containing "test" |
| `.test` | every field named `test`, at any depth, with everything inside it |
| `.test.a` | field `a` directly inside a field `test` (arrays in between are looked through, so `.users.name` finds every user's name) |
| `.users[0]` `.users[-1]` `.users[]` | first, last, or every element |
| `.sub.descr` | when no field has exactly that name, names starting with it: `.substances.description` |
| `.desc*` `.*Id` `.*_at` | names matching a pattern (`*` is any run of characters) |
| `."my key"` `.["a.b"]` `.*` | quoted names (always exact, never partial); any field |
| `.status error` | `status` fields whose value contains "error" |

Exact names win. `.test` shows only fields named `test` if there are any, and falls back to `testing`, `tests`, … only when there are none. The match count then says *partial*. Matching ignores case unless you type an uppercase letter. <kbd>Return</kbd> / <kbd>⌘G</kbd> jump to the next match, <kbd>⇧⌘G</kbd> to the previous one. <kbd>Esc</kbd> clears the filter and leaves you on the selected match, in its full context. **Filter Similar** (right-click) turns the selected `.users[3].name` into `.users[].name`, the same field in every element.

### Keyboard

| Key | |
|---|---|
| <kbd>↑</kbd> <kbd>↓</kbd> | move; <kbd>⌘↑</kbd> <kbd>⌘↓</kbd> first / last |
| <kbd>→</kbd> <kbd>←</kbd> | expand / collapse — or go to the first child / the parent |
| <kbd>⌥→</kbd> <kbd>⌥←</kbd>, <kbd>⌥</kbd>-click | expand / collapse everything inside |
| <kbd>⌥⌘→</kbd> <kbd>⌥⌘←</kbd> | expand / collapse all |
| <kbd>⌘1</kbd> … <kbd>⌘5</kbd> | show that many levels |
| <kbd>Space</kbd>, <kbd>⌘Y</kbd>, double-click | show the whole value (strings holding JSON are pretty-printed) |
| <kbd>⌘C</kbd> | copy the value (containers as indented JSON) |
| <kbd>⌥⌘C</kbd> | copy the path, in jq syntax: `.users[3].address.city` |

How it stays quick: a purpose-built parser reads the bytes once into a flat array of nodes. Strings and numbers aren't decoded until they're drawn. Only the rows on screen are drawn. A 180 MB file with 9 million values opens in about 0.6 s, and filtering it takes 80–150 ms off the main thread.

## Install

Requires macOS 14+, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
git clone https://github.com/janostik/pane.git
cd pane
make install        # builds Release, copies Pane.app to /Applications, links the `pane` command
make default        # optional: open .md, .json and .jsonl files in Pane by default
```

`make install` links `pane` into `/opt/homebrew/bin`. To put it elsewhere, use `make install BINDIR=~/.local/bin` (or any directory on your `PATH`). Piped input goes to a temporary file that is deleted when its window closes.

**Quick Look** registers on install. If <kbd>Space</kbd> still shows plain text, enable *Pane Quick Look* in **System Settings → General → Login Items & Extensions → Quick Look**, then run `qlmanage -r`.

**Coming from minmd / minjson?** Remove the old apps so their Quick Look extensions don't compete with Pane's: `rm -rf /Applications/minmd.app /Applications/minjson.app /opt/homebrew/bin/minjson`.

The build is ad-hoc signed (no Apple Developer account needed), so it's meant to be built locally.

## Development

```sh
make open    # generate Pane.xcodeproj and open it in Xcode
make build   # command-line Release build into ./build
make icon    # re-render the app icon from scripts/icon.json
```

The Xcode project is generated from `project.yml` and is not checked in.

```
App/              AppKit app: read-only documents, windows, menus, settings, file watcher
QuickLook/        Quick Look extension (picks the viewer per file)
Shared/           Preferences, palette, fonts, file-kind detection
Shared/Markdown/  Markdown renderer and viewer, syntax highlighter, Mermaid renderer
Shared/JSON/      JSON parser, filter, tree view and viewer
Shared/Resources/ Fonts and vendored JavaScript
bin/pane          The command-line launcher (bundled into the app)
```

**Adding a format:** add a case to `FileKind` (detection), a viewer under `Shared/<Format>/`, and a `ViewerDocument` subclass with a `DocumentWindowController` subclass in `App/`. Then register the document type in `project.yml` for both the app and the Quick Look extension.

Debugging: `open --env PANE_TRACE=/tmp/pane.log -a Pane file.md` writes launch milestones (ms since process start). `PANE_SNAPSHOT=/tmp/shot.png` saves a picture of the window, and `kill -USR1` takes another.

## License

MIT. Bundled third-party components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
