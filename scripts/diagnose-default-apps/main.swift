// macOS CI only: runs the app's own DefaultApps code against the real Launch
// Services database of a throwaway runner. See scripts/diagnose-default-apps.sh.
import AppKit
import UniformTypeIdentifiers

guard ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] == "true" else {
    print("This changes default apps and runs only on a CI runner."); exit(2)
}
// A macOS confirmation dialog would wait forever on a runner; say so instead.
let watchdog = DispatchSource.makeTimerSource(queue: .global())
watchdog.schedule(deadline: .now() + 120)
watchdog.setEventHandler { print("Timed out: a request to Launch Services did not finish."); exit(3) }
watchdog.resume()

let command = CommandLine.arguments[1], app = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
let apps = DefaultApps(application: app)

func printStatuses() -> [DefaultApps.Status] {
    let statuses = apps.statuses()
    for status in statuses {
        print("\(status.format.name): " + status.handlers.map { ".\($0.filenameExtension) \($0.type?.identifier ?? "no type") -> \($0.app ?? "no app")\($0.hasArkivIcon ? "" : " (Arkiv declares no icon)")" }.joined(separator: "; "))
    }
    print(DefaultApps.summary(statuses))
    return statuses
}

/// Every type any phase can touch, so the runner can be put back.
func currentHandlers() -> [String: String] {
    var handlers: [String: String] = [:]
    for type in DefaultAppFormat.all.flatMap(apps.types(for:)) { handlers[type.identifier] = NSWorkspace.shared.urlForApplication(toOpen: type)?.path }
    return handlers
}

switch command {
case "save":
    try JSONEncoder().encode(currentHandlers()).write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
    _ = printStatuses()
case "restore":
    let saved = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))
    for (identifier, path) in saved {
        guard let type = UTType(identifier) else { continue }
        do { try await NSWorkspace.shared.setDefaultApplication(at: URL(fileURLWithPath: path), toOpen: type) }
        catch { print("Could not restore \(identifier): \(error)") }
    }
case "set":
    _ = printStatuses()
    var failed = false
    for format in DefaultAppFormat.all {
        let outcome = await apps.makeDefault(format)
        print("Set \(format.name): \(outcome.problem ?? "verified") \(outcome.status.iconNote ?? "")")
        failed = failed || outcome.problem != nil
    }
    exit(failed ? 1 : 0)
case "verify":
    // A new process, so nothing cached by the one that made the change can help.
    let statuses = printStatuses()
    if CommandLine.arguments.count > 3 {
        let rar = statuses.flatMap(\.handlers).first { $0.filenameExtension == "rar" }?.type?.identifier
        guard rar == CommandLine.arguments[3] else { print("Expected .rar to be \(CommandLine.arguments[3])"); exit(1) }
    }
    exit(statuses.allSatisfy(\.isDefault) ? 0 : 1)
default:
    exit(2)
}
