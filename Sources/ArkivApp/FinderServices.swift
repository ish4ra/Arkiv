import AppKit
import ArkivThemes
import ArkivCore
import ArkivFinderIntegration

/// What a Finder operation asks of or shows to the person. Tests replace these
/// steps to run whole operations unattended; the app always uses the defaults.
struct FinderInteraction {
    var alert: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }
    var password: (_ archive: URL, _ retry: Bool, _ completion: @escaping (String?) -> Void) -> Void = {
        ArchivePasswordPrompt.ask(archive: $0, retry: $1, completion: $2)
    }
    /// The folder chosen for "Extract to…", or nil when the chooser is cancelled.
    var destination: (_ archive: URL) -> URL? = FinderInteraction.chooseDestination
    var warnings: (ArchiveExtractionReport) -> Void = { ExtractionFeedback.showWarnings($0) }
    var reveal: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }

    private static func chooseDestination(for archive: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "Extract"
        panel.message = "Create a separate folder for \(archive.lastPathComponent). Existing items are never replaced."
        // With browser windows open, activating would raise them; float the chooser
        // instead. A Finder-only session has no windows, so it takes focus for typing.
        if NSApp.activationPolicy() != .regular { NSApp.activate(ignoringOtherApps: true) }
        panel.level = .floating
        panel.orderFrontRegardless()
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// One main-app routing/operation owner shared by Services and Finder Sync.
/// Services and validated URL handoffs share the same safe extractor.
final class FinderServiceProvider: NSObject {
    private let openArchive: (URL) -> Void
    private let interaction: FinderInteraction
    private(set) var isBusy = false
    private var operation: FinderOperationWindow?
    private let worker = DispatchQueue(label: "xyz.isharalakshan.arkiv.finder", qos: .userInitiated)
    /// Called on the main thread for each validated request, Services included,
    /// before any of its UI appears.
    var onRequest: ((FinderAction) -> Void)?
    /// Called on the main thread when an operation has fully ended: its panel,
    /// alerts and any password retries are finished, or its chooser was cancelled.
    var onIdle: (() -> Void)?
    init(interaction: FinderInteraction = FinderInteraction(), openArchive: @escaping (URL) -> Void) {
        self.interaction = interaction; self.openArchive = openArchive
    }

    static func request(from pasteboard: NSPasteboard, userData: String?) throws -> FinderRequest {
        guard let value = userData, let action = FinderAction(rawValue: value) else {
            throw ArchiveFailure.message("Unknown Arkiv Finder action.")
        }
        let urls: [URL]
        if let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [:]), !objects.isEmpty {
            urls = objects.compactMap { ($0 as? NSURL).map { $0 as URL } }
            guard urls.count == objects.count, pasteboard.pasteboardItems?.count == objects.count else { throw ArchiveFailure.message("Invalid Finder selection.") }
        } else if let paths = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            guard paths.allSatisfy({ $0.hasPrefix("/") }) else { throw ArchiveFailure.message("Finder paths must be absolute.") }
            urls = paths.map { URL(fileURLWithPath: $0) }
        } else { throw ArchiveFailure.message("Select one archive in Finder.") }
        return try FinderRequest(action: action, urls: urls)
    }

    @objc func performFinderAction(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        // AppKit invokes Services selectors on the application's main thread.
        guard Thread.isMainThread else { error.pointee = "Arkiv could not receive this Finder request."; return }
        do {
            let request = try Self.request(from: pasteboard, userData: userData)
            try perform(request)
        } catch let failure { error.pointee = failure.localizedDescription as NSString }
    }

    /// No engine work or writes happen until the main app has validated the request.
    func perform(_ request: FinderRequest) throws {
        guard Thread.isMainThread else { throw FinderHandoffError.invalidRequest }
        onRequest?(request.action)
        if request.action == .open {
            // The browser owns activation: it first makes Arkiv a regular Dock app.
            openArchive(request.archive)
            return
        }
        guard !isBusy else { throw ArchiveFailure.message("Arkiv is already handling a Finder operation. Wait or cancel it before starting another.") }
        isBusy = true
        DispatchQueue.main.async { [self] in
            if request.action == .test { self.startTest(request) } else { self.start(request) }
        }
    }

    /// The development channel intentionally accepts allowlisted URL actions
    /// without sender authentication. Parsing and source validation still apply.
    /// A routing sink supports read-only packaged diagnostics without extraction.
    func receive(_ url: URL, dispatch: ((FinderRequest) throws -> Void)? = nil) throws {
        let handoff = try FinderHandoff(url: url)
        guard let action = FinderAction(rawValue: handoff.command.rawValue) else { throw FinderHandoffError.invalidRequest }
        let request = try FinderRequest(action: action, urls: [handoff.archive])
        if let dispatch { try dispatch(request) }
        else { try perform(FinderRequest(action: action, urls: [handoff.archive])) }
    }

    /// Nearby extractions appear naturally in the existing Finder directory.
    /// Only an explicitly chosen destination warrants a success reveal.
    static func showExtractionResult(_ output: URL, action: FinderAction,
                                     reveal: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }) {
        guard action == .extractTo else { return }
        reveal([output])
    }

    static func requiresDestinationSelection(_ action: FinderAction) -> Bool { action == .extractTo }

    private func startTest(_ request: FinderRequest, password: String? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        let operation = FinderOperationWindow(archive: request.archive, verb: "Testing")
        self.operation = operation; operation.showWindow(nil)
        let token = operation.cancellation
        worker.async { [self] in
            let throttle = FinderProgressThrottle()
            let result = Result {
                try LibArchiveEngine().test(request.archive, cancellation: token, password: password) { progress in
                    guard throttle.shouldUpdate() else { return }
                    DispatchQueue.main.async { [weak operation] in operation?.showProgress(progress) }
                }
            }
            DispatchQueue.main.async { [self] in
                defer { if !self.isBusy { self.onIdle?() } }
                self.isBusy = false; operation.finish(); operation.close(); self.operation = nil
                switch result {
                case .success(let value):
                    let alert = NSAlert(); alert.messageText = "Test Archive — " + value.state.rawValue
                    alert.informativeText = request.archive.lastPathComponent + "\n\n" + value.detail
                    alert.alertStyle = value.state == .ok ? .informational : .warning
                    _ = self.interaction.alert(alert)
                case .failure(let error):
                    if case ArchiveFailure.cancelled = error { return }
                    if ArchivePasswordPrompt.isPasswordFailure(error) {
                        self.isBusy = true
                        self.interaction.password(request.archive, password != nil) { [weak self] supplied in
                            guard let self else { return }
                            if let supplied { self.startTest(request, password: supplied) } else { self.isBusy = false }
                        }
                    } else { _ = self.interaction.alert(NSAlert(error: error)) }
                }
            }
        }
    }

    private func start(_ request: FinderRequest, password: String? = nil, chosenDestination: URL? = nil) {
        var destination = chosenDestination
        if Self.requiresDestinationSelection(request.action) && destination == nil {
            guard let url = interaction.destination(request.archive) else { isBusy = false; onIdle?(); return }
            destination = url
        }
        let operation = FinderOperationWindow(archive: request.archive)
        self.operation = operation
        operation.showWindow(nil)
        operation.window?.orderFrontRegardless()
        let token = operation.cancellation
        let parent = destination
        worker.async { [self] in
            // The callback is serial on this worker; throttle updates without touching AppKit here.
            let throttle = FinderProgressThrottle()
            let result = Result {
                try FinderExtractor().extractReporting(request, destination: parent, password: password, cancellation: token) { progress in
                    guard throttle.shouldUpdate() else { return }
                    DispatchQueue.main.async { [weak operation] in
                        operation?.showProgress(progress)
                    }
                }
            }
            DispatchQueue.main.async { [self] in
                defer { if !self.isBusy { self.onIdle?() } }
                self.isBusy = false
                operation.finish(); operation.close(); self.operation = nil
                ExtractionFeedback.completed(result)
                switch result {
                case .success(let output):
                    Self.showExtractionResult(output.url, action: request.action, reveal: self.interaction.reveal)
                    self.interaction.warnings(output)
                case .failure(let failure):
                    if case ArchiveFailure.cancelled = failure { return }
                    if ArchivePasswordPrompt.isPasswordFailure(failure) {
                        self.isBusy = true
                        self.interaction.password(request.archive, password != nil) { [weak self] supplied in
                            guard let self else { return }
                            if let supplied { self.start(request, password: supplied, chosenDestination: parent) }
                            else { self.isBusy = false }
                        }
                    } else if let recovery = failure as? FinderExtractionFailure {
                        let alert = NSAlert()
                        alert.messageText = "Finder extraction stopped"
                        alert.informativeText = recovery.localizedDescription
                        alert.addButton(withTitle: "OK")
                        alert.addButton(withTitle: "Show Extracted Files")
                        if self.interaction.alert(alert) == .alertSecondButtonReturn {
                            self.interaction.reveal([recovery.recoveryURL])
                        }
                    } else { _ = self.interaction.alert(NSAlert(error: failure)) }
                }
            }
        }
    }
}

private final class FinderProgressThrottle: @unchecked Sendable {
    private var last = Date.distantPast
    func shouldUpdate() -> Bool {
        let now = Date()
        guard now.timeIntervalSince(last) >= 0.1 else { return false }
        last = now; return true
    }
}

final class FinderOperationWindow: NSWindowController, NSWindowDelegate {
    let cancellation = ArchiveCancellation()
    private var running = true
    private var cancelling = false
    private let status = NSTextField(labelWithString: "Validating and extracting…")
    init(archive: URL, verb: String = "Extracting") {
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 140),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Arkiv — \(verb)"
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = true
        status.stringValue = "Validating and \(verb.lowercased())…"
        window.tabbingMode = .disallowed; window.isReleasedWhenClosed = false
        window.delegate = self; window.center()
        let name = NSTextField(labelWithString: archive.lastPathComponent)
        name.font = .systemFont(ofSize: 13, weight: .semibold); name.lineBreakMode = .byTruncatingMiddle
        status.font = .systemFont(ofSize: 12); status.textColor = .secondaryLabelColor
        let spinner = NSProgressIndicator(); spinner.style = .spinning; spinner.controlSize = .small
        spinner.startAnimation(nil)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelOperation(_:)))
        cancel.bezelStyle = .rounded; cancel.keyEquivalent = "\u{1b}"
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [spinner, status, NSView(), cancel]); footer.spacing = 10
        let texts = NSStackView(views: [name, footer]); texts.orientation = .vertical
        texts.alignment = .leading; texts.spacing = 12
        footer.widthAnchor.constraint(equalTo: texts.widthAnchor).isActive = true
        // Finder's own icon for this archive, not the in-app Document Icon Theme,
        // so this panel matches the file sitting underneath it in Finder.
        let icon = NSImageView(image: Self.finderIcon(for: archive))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let content = NSStackView(views: [icon, texts]); content.orientation = .horizontal
        content.alignment = .centerY; content.spacing = 14
        content.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        texts.widthAnchor.constraint(equalToConstant: 360).isActive = true
        window.contentView = content
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    /// The icon Finder displays for `archive`; see `FinderArchiveIcon`.
    /// Never mutates the (shared) image; callers size it through `NSImageView`.
    static func finderIcon(for archive: URL, resolver: FinderArchiveIcon = .live) -> NSImage {
        resolver.icon(for: archive)
    }

    override func cancelOperation(_ sender: Any?) { cancelling = true; cancellation.cancel(); status.stringValue = "Cancelling…" }
    func showProgress(_ progress: ArchiveProgress) {
        guard running && !cancelling else { return }
        status.stringValue = "\(progress.files) entries · \(ByteCountFormatter.string(fromByteCount: Int64(progress.bytes), countStyle: .file))"
    }
    func finish() { running = false }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if running { cancelOperation(nil); return false }
        return true
    }
}
