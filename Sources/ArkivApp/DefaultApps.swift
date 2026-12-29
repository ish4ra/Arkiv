import AppKit
import UniformTypeIdentifiers

/// One archive format in Settings → Default App, matching one
/// `CFBundleDocumentTypes` entry in Info.plist (a test keeps the two equal).
struct DefaultAppFormat: Equatable {
    let name: String
    /// The last extensions macOS looks at. It types `a.tar.gz` by `gz` alone.
    let extensions: [String]
    /// File name endings shown to the person, including those compound ones.
    let endings: [String]
    /// The types Arkiv declares, its icon's primary type first.
    let declaredTypes: [String]

    private init(_ name: String, _ extensions: [String], compound: [String] = [], types: [String]) {
        self.name = name; self.extensions = extensions; declaredTypes = types
        endings = (extensions + compound).map { "." + $0 }
    }

    static let all = [
        DefaultAppFormat("ZIP", ["zip"], types: ["public.zip-archive"]),
        DefaultAppFormat("7z", ["7z"], types: ["org.7-zip.7-zip-archive"]),
        DefaultAppFormat("RAR", ["rar"], types: ["com.rarlab.rar-archive"]),
        DefaultAppFormat("TAR", ["tar"], types: ["public.tar-archive"]),
        DefaultAppFormat("GZIP", ["gz"], compound: ["tar.gz"], types: ["org.gnu.gnu-zip-archive"]),
        DefaultAppFormat("BZIP2", ["bz2"], compound: ["tar.bz2"], types: ["public.bzip2-archive"]),
        DefaultAppFormat("XZ", ["xz"], compound: ["tar.xz"], types: ["org.tukaani.xz-archive"]),
        DefaultAppFormat("Zstandard", ["zst", "tzst"], compound: ["tar.zst"],
                         types: ["org.zstandard.zstd", "com.facebook.zstandard-archive", "com.facebook.zstandard-tar-archive"]),
        DefaultAppFormat("TGZ", ["tgz"], types: ["org.gnu.gnu-zip-tar-archive"]),
        DefaultAppFormat("TBZ2", ["tbz2", "tbz"], types: ["public.tar-bzip2-archive"]),
        DefaultAppFormat("TXZ", ["txz"], types: ["org.tukaani.tar-xz-archive"]),
    ]
}

/// The parts of Launch Services that default-app management uses; replaced in tests.
struct DefaultAppsWorkspace {
    /// The type this Mac gives files with an extension. Another app's type can win.
    var type: (_ filenameExtension: String) -> UTType?
    /// A type by identifier, or nil when this Mac does not know it.
    var knownType: (_ identifier: String) -> UTType?
    var handler: (UTType) -> URL?
    var setHandler: (_ application: URL, UTType) async throws -> Void
    var bundleIdentifier: (URL) -> String?
    /// Whether Arkiv declares a document icon that covers this type.
    var hasArkivIcon: (UTType) -> Bool
    var isReadOnlyVolume: (URL) -> Bool
    var pause: () async -> Void

    static func live(application: URL) -> DefaultAppsWorkspace {
        let icons = BundledDocumentIcons(
            documentTypes: Bundle(url: application)?.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? [],
            iconURL: { _ in nil })
        return DefaultAppsWorkspace(
            type: { UTType(filenameExtension: $0) },
            knownType: { UTType($0) },
            handler: { NSWorkspace.shared.urlForApplication(toOpen: $0) },
            setHandler: { try await NSWorkspace.shared.setDefaultApplication(at: $0, toOpen: $1) },
            bundleIdentifier: { Bundle(url: $0)?.bundleIdentifier },
            hasArkivIcon: { icons.iconFileName(for: $0) != nil },
            isReadOnlyVolume: { (try? $0.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true },
            pause: { try? await Task.sleep(nanoseconds: 200_000_000) })
    }
}

/// Reads and, only when asked, changes which app opens each archive format.
/// Nothing here runs at launch or after an update; Settings calls `makeDefault`
/// from its two kinds of button and nowhere else.
struct DefaultApps {
    let application: URL
    var workspace: DefaultAppsWorkspace

    init(application: URL = Bundle.main.bundleURL, workspace: DefaultAppsWorkspace? = nil) {
        self.application = application
        self.workspace = workspace ?? .live(application: application)
    }

    struct Handler: Equatable {
        let filenameExtension: String
        let type: UTType?
        /// The app's display name; nil when no app opens the type.
        let app: String?
        let isArkiv: Bool
        let hasArkivIcon: Bool
    }

    struct Status: Equatable {
        let format: DefaultAppFormat
        /// One per extension: `.zst` and `.tzst` can have different types and apps.
        let handlers: [Handler]

        var isDefault: Bool { handlers.allSatisfy(\.isArkiv) }
        /// "Opens in Keka", or each extension's app when they differ.
        var summary: String {
            let apps = handlers.map { $0.app ?? "no app" }
            if Set(apps).count == 1 { return handlers[0].app.map { "Opens in \($0)" } ?? "No default app" }
            return "Opens in " + zip(handlers, apps).map { "\($1) (.\($0.filenameExtension))" }.joined(separator: ", ")
        }
        /// Said instead of promising an icon that Arkiv does not declare.
        var iconNote: String? {
            let foreign = handlers.filter { $0.isArkiv && !$0.hasArkivIcon }
            guard !foreign.isEmpty else { return nil }
            return foreign.map { "." + $0.filenameExtension }.joined(separator: " and ")
                + " uses a type from another app, so Finder may not show Arkiv’s icon."
        }
    }

    struct Outcome: Equatable {
        let status: Status
        /// Why the format still does not open in Arkiv; nil when it does.
        let problem: String?
    }

    /// Set only when Arkiv cannot usefully become a default from where it runs:
    /// the path would stop existing once the disk image or translocated copy goes.
    var locationProblem: String? {
        let path = application.path
        guard path.contains("/AppTranslocation/") || (path.hasPrefix("/Volumes/") && workspace.isReadOnlyVolume(application)) else { return nil }
        return "Move Arkiv to the Applications folder and open it from there first. macOS cannot keep a disk image or temporary copy as the default app."
    }

    func status(_ format: DefaultAppFormat) -> Status {
        Status(format: format, handlers: format.extensions.map { ext in
            let type = workspace.type(ext)
            let app = type.flatMap(workspace.handler)
            return Handler(filenameExtension: ext, type: type, app: app.map(Self.name), isArkiv: isArkiv(app),
                           hasArkivIcon: type.map(workspace.hasArkivIcon) ?? false)
        })
    }
    func statuses() -> [Status] { DefaultAppFormat.all.map(status) }

    static func summary(_ statuses: [Status]) -> String {
        let count = statuses.filter(\.isDefault).count
        if count == statuses.count { return "Arkiv is the default for all \(count) formats" }
        return count == 0 ? "Arkiv is not the default for any format" : "Arkiv is the default for \(count) of \(statuses.count) formats"
    }

    /// Every type a change must cover: what this Mac gives each extension now,
    /// then Arkiv's declared types that this Mac knows, for when that changes.
    func types(for format: DefaultAppFormat) -> [UTType] {
        var seen = Set<UTType>()
        return (format.extensions.compactMap(workspace.type) + format.declaredTypes.compactMap(workspace.knownType))
            .filter { seen.insert($0).inserted }
    }

    /// Makes Arkiv the default for one format. macOS may ask the person first.
    /// The API's own result is not trusted: only reading the handler back counts.
    @MainActor
    func makeDefault(_ format: DefaultAppFormat) async -> Outcome {
        if let locationProblem { return Outcome(status: status(format), problem: locationProblem) }
        var failure: Error?
        let live = Set(format.extensions.compactMap(workspace.type))
        for type in types(for: format) where !isArkiv(workspace.handler(type)) {
            do {
                try await workspace.setHandler(application, type)
                // Launch Services can take a moment to report a change it accepted.
                for _ in 0..<10 where !isArkiv(workspace.handler(type)) { await workspace.pause() }
            } catch {
                // Declining once is an answer for the whole format: do not ask again
                // about its other types. Changes already accepted stay in place.
                if Self.isCancellation(error) { failure = error; break }
                // A type no extension uses here cannot stop these files opening in Arkiv.
                if live.contains(type) { failure = failure ?? error }
            }
        }
        let status = status(format)
        guard !status.isDefault else { return Outcome(status: status, problem: nil) }
        return Outcome(status: status, problem: failure.map(Self.reason) ?? "macOS accepted the request but did not change the app.")
    }

    private func isArkiv(_ app: URL?) -> Bool {
        guard let app, let identifier = workspace.bundleIdentifier(application) else { return false }
        return workspace.bundleIdentifier(app) == identifier
    }

    static func name(of app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path)
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func isCancellation(_ error: Error) -> Bool {
        var next: NSError? = error as NSError
        while let current = next {
            if (current.domain == NSCocoaErrorDomain && current.code == NSUserCancelledError)
                || (current.domain == NSOSStatusErrorDomain && current.code == -128) { return true }
            next = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    static func reason(_ error: Error) -> String {
        if isCancellation(error) { return "You kept the current app." }
        let code = error as NSError
        return "macOS refused the change: \(code.localizedDescription) (\(code.domain) \(code.code))"
    }
}
