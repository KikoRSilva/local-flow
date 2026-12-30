import AppKit

let arguments = CommandLine.arguments
if let flag = arguments.firstIndex(of: "--eval") {
    // Quality check from the command line: no UI, microphone or hotkey.
    guard arguments.indices.contains(flag + 1) else {
        FileHandle.standardError.write(Data("Usage: LocalFlow --eval <manifest>\n".utf8))
        exit(1)
    }
    let manifest = URL(fileURLWithPath: arguments[flag + 1])
    Task.detached { exit(await EvalRunner.run(manifest: manifest)) }
    dispatchMain()
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
