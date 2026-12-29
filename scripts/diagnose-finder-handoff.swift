// macOS CI: deliver all nine custom URLs through real NSWorkspace to the packaged
// Arkiv executable, then await AppKit receiver acknowledgements. No extraction.
import AppKit

let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tests/fixtures")

/// `suffix` names the selected file; `sources` are real fixtures by suffix, or none for an empty ZIP.
func runProbe(firstCommand: String, suffix: String, sources: [String: String]) throws -> Int32 {
let app = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
let nonce = UUID().uuidString
let root = FileManager.default.temporaryDirectory.appendingPathComponent("Arkiv-handoff-" + nonce)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: root) }
let archive = root.appendingPathComponent("日本語 & # percent%." + suffix)
for (suffix, fixture) in sources {
    try FileManager.default.copyItem(at: fixtures.appendingPathComponent(fixture), to: root.appendingPathComponent("日本語 & # percent%." + suffix))
}
if sources.isEmpty { try Data([0x50, 0x4b, 0x05, 0x06] + Array(repeating: UInt8(0), count: 18)).write(to: archive) }
let expected: Set<String> = ["zip", "sevenZip", "password", "addArchive", "open", "extractHere", "extractFolder", "extractTo", "test"]
var received: Set<String> = []
var failure = false
var launched = false
var warmCompleted = false
var child: NSRunningApplication?
let center = DistributedNotificationCenter.default()
let observer = center.addObserver(forName: Notification.Name("xyz.isharalakshan.arkiv.finder-delivery-diagnostic"),
                                  object: nonce, queue: .main) { notification in
    guard let command = notification.userInfo?["command"] as? String, expected.contains(command) else {
        failure = true; return
    }
    if command == firstCommand, notification.userInfo?["browserWindows"] as? Int != 0 {
        failure = true; return
    }
    received.insert(command)
}
defer {
    center.removeObserver(observer)
    // Only the isolated application instance created by this probe is cleaned up.
    if let child, !child.isTerminated {
        child.forceTerminate()
        let cleanupDeadline = Date().addingTimeInterval(5)
        while !child.isTerminated && Date() < cleanupDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }
}
let commands = [firstCommand] + ["zip", "sevenZip", "password", "addArchive", "open", "extractHere", "extractFolder", "extractTo", "test"].filter { $0 != firstCommand }
let urls = commands.map { command -> URL in
    var components = URLComponents()
    components.scheme = "arkiv-finder"; components.host = ["zip", "sevenZip", "password", "addArchive"].contains(command) ? "create" : "action"; components.path = "/v1"
    components.queryItems = [URLQueryItem(name: "command", value: command), URLQueryItem(name: "file", value: archive.absoluteString)]
    return components.url!
}
let configuration = NSWorkspace.OpenConfiguration()
configuration.createsNewApplicationInstance = true
configuration.arguments = ["--verify-finder-url-delivery", nonce, "--finder-action"]
configuration.addsToRecentItems = false
configuration.activates = false
NSWorkspace.shared.open([urls[0]], withApplicationAt: app, configuration: configuration) { application, error in
    DispatchQueue.main.async {
        child = application
        launched = application != nil && error == nil
        guard launched else { failure = true; return }
        // Also exercise delivery to the already-running app, without new arguments.
        let existing = NSWorkspace.OpenConfiguration()
        existing.addsToRecentItems = false
        NSWorkspace.shared.open(Array(urls.dropFirst()), withApplicationAt: app, configuration: existing) { running, error in
            DispatchQueue.main.async {
                warmCompleted = true
                if error != nil || running?.processIdentifier != child?.processIdentifier { failure = true }
            }
        }
    }
}
let deadline = Date().addingTimeInterval(30)
while !failure && (!launched || !warmCompleted || received != expected) && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
guard launched, warmCompleted, !failure, received == expected else {
    fputs("Packaged Finder URL delivery failed or did not reach all nine app routing callbacks for .\(suffix)\n", stderr)
    return 1
}
print(".\(suffix): verified real NSWorkspace → packaged AppKit URL receipt → all nine Finder action callbacks (read-only extraction dispatch intercepted)")

return 0
}
let probes: [(command: String, suffix: String, sources: [String: String])] = [
    ("zip", "zip", [:]),
    ("sevenZip", "7z", ["7z": "basic.7z"]),
    ("extractHere", "rar", ["rar": "rar/rar4-stored.rar"]),
    ("extractFolder", "tar.gz", ["tar.gz": "compressed.tar.gz"]),
    ("test", "7z.001", ["7z.001": "split-sevenzip/lzma2.7z.001", "7z.002": "split-sevenzip/lzma2.7z.002",
                         "7z.003": "split-sevenzip/lzma2.7z.003", "7z.004": "split-sevenzip/lzma2.7z.004"]),
]
for probe in probes {
    let result = try runProbe(firstCommand: probe.command, suffix: probe.suffix, sources: probe.sources)
    if result != 0 { exit(result) }
}
exit(0)
