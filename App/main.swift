import AppKit

Trace.mark("main")
// The first document controller created becomes the shared one.
_ = DocumentController()
let delegate = AppDelegate()
NSApplication.shared.delegate = delegate
_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
