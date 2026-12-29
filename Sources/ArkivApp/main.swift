import AppKit
import Sparkle
import FinderSync
import ArkivFinderIntegration
import ArkivCore
import ArkivPresentation

/// How the running process presents itself to the system. Tests use `.inert`
/// so they never change the test runner's Dock presence or quit it.
struct AppPresence {
    var setActivationPolicy: (NSApplication.ActivationPolicy) -> Void
    var terminate: () -> Void
    static let inert = AppPresence(setActivationPolicy: { _ in }, terminate: {})
    static let live = AppPresence(setActivationPolicy: { _ = NSApp.setActivationPolicy($0) },
                                  terminate: { NSApp.terminate(nil) })
}

/// Arkiv is an `LSUIElement` app, so a launch never puts it in the Dock by itself.
/// An interactive launch (Applications, Dock, Spotlight, opening an archive)
/// becomes a regular Dock app before its first window. A launch made only for a
/// Finder operation stays an accessory app: it shows just its chooser, progress
/// panel and prompts, and quits once the operation has fully ended. Anything
/// interactive later in that session (reopening the app, Open in Arkiv) promotes
/// it to a regular app, which then stays open like any other.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences: AppPreferences
    private let recents: RecentArchives
    private let updates: UpdateController
    private let launchArguments: [String]
    private let presentFinderSetup: (() -> Void)?
    private let presence: AppPresence
    /// Whether the process is currently a regular (Dock) app rather than an accessory.
    private(set) var isForeground: Bool
    /// Whether the user has engaged Arkiv's own UI in this process.
    private(set) var isInteractive = false
    override convenience init() {
        self.init(updates: UpdateController(), launchArguments: CommandLine.arguments, presence: .live)
    }
    init(updates: UpdateController, launchArguments: [String], presentFinderSetup: (() -> Void)? = nil, recents: RecentArchives = RecentArchives(), preferences: AppPreferences = AppPreferences(), presence: AppPresence = .inert) {
        self.preferences = preferences
        self.recents = recents
        self.updates = updates; self.launchArguments = launchArguments; self.presentFinderSetup = presentFinderSetup
        self.presence = presence
        isForeground = Self.launchActivationPolicy(arguments: launchArguments) == .regular
        super.init()
        recents.open = { [weak self] url in self?.open(url) }
        finderServices.onRequest = { [weak self] action in
            if action != .open { self?.enterBackground() }
        }
        finderServices.onIdle = { [weak self] in self?.scheduleBackgroundExit() }
        creation.onIdle = { [weak self] in self?.scheduleBackgroundExit() }
        updates.deferral.isWorkInProgress = { [weak self] in self?.isWorkInProgress ?? false }
        updates.deferral.isOnboardingVisible = { [weak self] in self?.finderSetup.window?.isVisible ?? false }
    }
    private let finderDeliveryDiagnostic = FinderDeliveryDiagnostic.fromArguments()
    private(set) lazy var settings = SettingsWindowController(preferences: preferences, recents: recents,
        updates: updates, showFinder: { [weak self] in self?.showFinderIntegration(nil) })
    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: LegalNotices.credits()])
    }
    @objc func showLegalNotices(_ sender: Any?) {
        guard let url = LegalNotices.resource(LegalNotices.noticesFile) else { NSSound.beep(); return }
        NSWorkspace.shared.open(url)
    }
    @objc func showSettings(_ sender: Any?) {
        beginInteractiveSession()
        settings.present()
    }
    func showSettings(pane: SettingsWindowController.Pane?) {
        beginInteractiveSession()
        settings.present(pane: pane)
    }
    private lazy var finderSetup = FinderSetupWindowController()
    private let creation = ArchiveCreationController()
    private var handledLaunchRequest = false
    private var startedInteractiveSession = false
    private var windows: [BrowserWindowController] = []
    private lazy var finderServices = FinderServiceProvider { [weak self] url in
        self?.open(url)
        self?.finderDeliveryDiagnostic?.record(.open)
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        preferences.appearance.apply()
        NSApp.servicesProvider = finderServices
    }
    static func shouldShowInitialBrowser(arguments: [String], handledRequest: Bool) -> Bool {
        !arguments.contains("--finder-action") && !handledRequest
    }
    /// Set in main.swift before the app finishes launching. Finder Sync launches
    /// pass `--finder-action`; every other launch is a regular app from the start.
    static func launchActivationPolicy(arguments: [String]) -> NSApplication.ActivationPolicy {
        arguments.contains("--finder-action") ? .accessory : .regular
    }
    /// A background (Finder-only) session ends once nothing is left on screen or running.
    static func shouldEndBackgroundSession(interactive: Bool, busy: Bool, visibleWindows: Bool) -> Bool {
        !interactive && !busy && !visibleWindows
    }
    /// Services deliver their request just after a non-default launch.
    static let serviceRequestGrace: TimeInterval = 1
    /// Lets the completion sound finish and a follow-up Finder action reuse this process.
    static let backgroundExitDelay: TimeInterval = 2
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.global(qos: .utility).async { ArchiveOpenSession.cleanStaleTemporaryData() }
        buildMenus()
        guard Self.shouldShowInitialBrowser(arguments: launchArguments, handledRequest: handledLaunchRequest) else {
            scheduleBackgroundExit()
            return
        }
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        if isDefaultLaunch || finderDeliveryDiagnostic != nil { showInitialBrowser(); return }
        // A Finder Services launch is not a default launch and carries no arguments.
        // Its request arrives just after launch; show the browser only if none does.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.serviceRequestGrace) { [weak self] in
            guard let self, !self.receivedFinderRequest, !self.isInteractive else { return }
            self.showInitialBrowser()
        }
    }
    private func showInitialBrowser() {
        enterForeground()
        if windows.isEmpty { newWindow(nil) }
        NSApp.activate(ignoringOtherApps: true)
        beginInteractiveSession()
    }
    private var receivedFinderRequest = false
    /// Makes Arkiv a regular Dock app with a menu bar. Called before any of its
    /// own windows appear, and before activation, so the menu bar is in place.
    func enterForeground() {
        isInteractive = true
        guard !isForeground else { return }
        isForeground = true
        presence.setActivationPolicy(.regular)
    }
    /// A Finder operation in a process nobody has used interactively (a Services
    /// launch) leaves the Dock and shows only its own panels.
    func enterBackground() {
        receivedFinderRequest = true
        guard !isInteractive, isForeground else { return }
        isForeground = false
        presence.setActivationPolicy(.accessory)
    }
    private var isBusy: Bool {
        finderServices.isBusy || creation.isBusy || creation.isPresentingSetup || windows.contains(where: \.isBusy)
    }
    /// Running archive work, or a question or result still waiting for an answer.
    private var isWorkInProgress: Bool {
        isBusy || NSApp.modalWindow != nil || windows.contains { $0.window?.attachedSheet != nil }
    }
    private var pendingBackgroundExit: DispatchWorkItem?
    /// Quits a Finder-only session shortly after its operation has fully ended,
    /// as Archive Utility does. Never quits once the user has opened Arkiv.
    /// Each call replaces the pending check, so the latest operation gets the full delay.
    private func scheduleBackgroundExit() {
        pendingBackgroundExit?.cancel()
        pendingBackgroundExit = nil
        guard !isInteractive, finderDeliveryDiagnostic == nil else { return }
        let check = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingBackgroundExit = nil
            guard Self.shouldEndBackgroundSession(interactive: self.isInteractive, busy: self.isBusy,
                visibleWindows: NSApp.windows.contains { $0.isVisible }) else { return }
            self.presence.terminate()
        }
        pendingBackgroundExit = check
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.backgroundExitDelay, execute: check)
    }
    private func beginInteractiveSession() {
        enterForeground()
        guard !startedInteractiveSession, finderDeliveryDiagnostic == nil else { return }
        startedInteractiveSession = true
        updates.start()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let presentFinderSetup = self.presentFinderSetup { presentFinderSetup() }
            else { self.finderSetup.presentIfNeeded() }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        windows.forEach { $0.endArchiveSession() }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        finderSetup.refresh()
        if !windows.isEmpty { beginInteractiveSession() }
    }
    @objc func newWindow(_ sender: Any?) { enterForeground(); makeWindow().showWindow(nil) }
    private func makeWindow() -> BrowserWindowController {
        let recents = self.recents
        let controller = BrowserWindowController()
        controller.preferences = preferences
        controller.recentArchives = { recents.recentURLs }
        windows.append(controller)
        controller.onOpenURLs = { [weak self, weak controller] urls in
            for url in urls { self?.open(url, preferred: controller?.windowID) }
        }
        controller.onCreate = { [weak self] in self?.createArchive(nil) }
        controller.onShowSettings = { [weak self] pane in self?.showSettings(pane: pane) }
        controller.onAcceptedArchive = { [weak self] url,nested in self?.recents.accepted(url,nested:nested) }
        controller.onClose = { [weak self, weak controller] in
            self?.windows.removeAll { $0 === controller }
        }
        controller.onOpen = { [weak self, weak controller] in self?.openArchive(controller) }
        controller.onOpenNestedArchive = { [weak self, weak controller] snapshot, source in
            guard let self else { return }
            let child = self.makeWindow()
            child.nestedParentName = controller?.window?.title
            child.adoptNestedArchive(snapshot, source: source)
            child.showWindow(nil)
            child.window?.makeKeyAndOrderFront(nil)
            self.beginInteractiveSession()
        }
        return controller
    }
    @objc func openArchive(_ sender: Any?) {
        let preferred = (sender as? BrowserWindowController)?.windowID
            ?? windows.first(where: { $0.window === NSApp.keyWindow })?.windowID
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Open an archive to browse its contents."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url, preferred: preferred) }
    }
    private func open(_ url: URL, preferred: UUID? = nil) {
        enterForeground()
        let preferred = preferred ?? windows.first(where: { $0.window === NSApp.keyWindow })?.windowID
        let id = BrowserPresentation.window(for: url, preferred: preferred, among: windows.map(\.routingState))
        let controller = windows.first(where: { $0.windowID == id }) ?? makeWindow()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        beginInteractiveSession()
        if controller.archiveURL == nil { controller.load(url) }
        else if let accepted = controller.recentArchiveURL { recents.accepted(accepted) }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let wasForeground = isForeground
        enterForeground()
        if !flag {
            if let controller = windows.last { controller.showWindow(nil) }
            else { newWindow(nil) }
        }
        // A background (accessory) process is not activated by the reopen itself.
        if !wasForeground { NSApp.activate(ignoringOtherApps: true) }
        beginInteractiveSession()
        return true
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        handledLaunchRequest = true
        for url in urls {
            if url.scheme == FinderHandoff.scheme && url.host == "create" {
                do {
                    let request = try CreationHandoff(url: url)
                    if let diagnostic = finderDeliveryDiagnostic {
                        diagnostic.recordCommand(request.command.rawValue, browserWindows: windows.count)
                    } else if request.command == .zip || request.command == .sevenZip {
                        try creation.compress(request.sources, format: request.command == .sevenZip ? .sevenZip : .zip)
                    }
                    else { creation.present(request.sources, parent: windows.first(where: { $0.window === NSApp.keyWindow })?.window, encrypted: request.command == .password) }
                } catch { NSAlert(error: error).runModal(); scheduleBackgroundExit() }
            } else if url.scheme == FinderHandoff.scheme {
                do {
                    if let diagnostic = finderDeliveryDiagnostic {
                        try finderServices.receive(url) { request in
                            if request.action == .open { try self.finderServices.perform(request) }
                            else { diagnostic.recordCommand(request.action.rawValue, browserWindows: self.windows.count) } // Read-only CI; never extract.
                        }
                    } else { try finderServices.receive(url) }
                }
                catch { NSAlert(error: error).runModal(); scheduleBackgroundExit() }
            } else if url.isFileURL { open(url) }
        }
    }
    @objc func createArchive(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        panel.prompt = "Add"; panel.message = "Choose files and folders for a new ZIP archive."
        guard panel.runModal() == .OK else { return }
        creation.present(panel.urls, parent: windows.first(where: { $0.window === NSApp.keyWindow })?.window)
    }

    @objc private func showAppearanceSettings(_ sender: Any?) { showSettings(pane: .appearance) }

    @objc private func showFinderIntegration(_ sender: Any?) {
        enterForeground()
        finderSetup.showSetup()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if finderServices.isBusy || creation.isBusy || windows.contains(where: \.isBusy) {
            let alert = NSAlert()
            alert.messageText = "An archive operation is still running"
            alert.informativeText = "Cancel it and wait for cleanup before quitting."
            alert.runModal()
            return .terminateCancel
        }
        return .terminateNow
    }
    @objc func testArchiveFile(_ sender: Any?) {
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.prompt = "Test"; panel.message = "Select an archive to test, including a damaged archive."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try finderServices.perform(FinderRequest(action: .test, urls: [url])) }
        catch { NSAlert(error: error).runModal() }
    }
    func buildMenus() {
        let main = NSMenu()
        let application = NSMenu()
        let about = application.addItem(withTitle: "About Arkiv", action: #selector(showAbout(_:)), keyEquivalent: "")
        about.target = self
        let legal = application.addItem(withTitle: "Licences and Acknowledgements…", action: #selector(showLegalNotices(_:)), keyEquivalent: "")
        legal.target = self
        let settingsItem = application.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        application.addItem(.separator())
        updates.addMenuItems(to: application)
        let finder = application.addItem(withTitle: "Finder Integration…", action: #selector(showFinderIntegration(_:)), keyEquivalent: "")
        finder.target = self
        application.addItem(.separator())
        application.addItem(withTitle: "Hide Arkiv", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        application.addItem(withTitle: "Quit Arkiv", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Quick Look", action: #selector(BrowserWindowController.quickLookSelectedFile(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Open", action: #selector(BrowserWindowController.openSelectedFile(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Open as Archive", action: #selector(BrowserWindowController.openSelectedArchive(_:)), keyEquivalent: "")
        let new = file.addItem(withTitle: "New Window", action: #selector(newWindow(_:)), keyEquivalent: "n"); new.target = self
        let create = file.addItem(withTitle: "Create Archive…", action: #selector(createArchive(_:)), keyEquivalent: "N"); create.target = self
        let open = file.addItem(withTitle: "Open Archive…", action: #selector(openArchive(_:)), keyEquivalent: "o"); open.target = self
        let recent = file.addItem(withTitle:"Open Recent",action:nil,keyEquivalent:"")
        recent.submenu = recents.menu
        file.addItem(.separator())
        file.addItem(withTitle: "Replace File…", action: #selector(BrowserWindowController.replaceSelected(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Replace Folder…", action: #selector(BrowserWindowController.replaceSelectedFolder(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Update Selected Files…", action: #selector(BrowserWindowController.updateSelectedFiles(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Update Folder…", action: #selector(BrowserWindowController.updateSelectedFolder(_:)), keyEquivalent: "")
        file.addItem(withTitle: "New Folder…", action: #selector(BrowserWindowController.newFolder(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Rename…", action: #selector(BrowserWindowController.renameSelected(_:)), keyEquivalent: "")
        let delete = file.addItem(withTitle: "Delete…", action: #selector(BrowserWindowController.deleteSelected(_:)), keyEquivalent: "\u{8}")
        delete.keyEquivalentModifierMask = [.command]
        file.addItem(withTitle: "Add Files…", action: #selector(BrowserWindowController.addFiles(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Add Folder…", action: #selector(BrowserWindowController.addFolder(_:)), keyEquivalent: "")
        file.addItem(.separator())
        file.addItem(withTitle: "Extract Selected…", action: #selector(BrowserWindowController.extractSelected(_:)), keyEquivalent: "e")
        file.addItem(withTitle: "Extract All…", action: #selector(BrowserWindowController.extractAll(_:)), keyEquivalent: "E")
        file.addItem(withTitle: "Test Archive", action: #selector(BrowserWindowController.testArchive(_:)), keyEquivalent: "t")
        let testFile = file.addItem(withTitle: "Test Archive File…", action: #selector(testArchiveFile(_:)), keyEquivalent: "T"); testFile.target = self
        file.addItem(withTitle: "Archive Info", action: #selector(BrowserWindowController.showInfo(_:)), keyEquivalent: "i")
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Find", action: #selector(BrowserWindowController.focusSearch(_:)), keyEquivalent: "f")
        let go = NSMenu(title: "Go")
        go.addItem(withTitle: "Back", action: #selector(BrowserWindowController.goBack(_:)), keyEquivalent: "[")
        go.addItem(withTitle: "Forward", action: #selector(BrowserWindowController.goForward(_:)), keyEquivalent: "]")
        go.addItem(withTitle: "Parent Folder", action: #selector(BrowserWindowController.goUp(_:)), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Show Toolbar", action: #selector(NSWindow.toggleToolbarShown(_:)), keyEquivalent: "t").keyEquivalentModifierMask = [.command, .option]
        view.addItem(withTitle: "Customize Toolbar…", action: #selector(NSWindow.runToolbarCustomizationPalette(_:)), keyEquivalent: "")
        view.addItem(.separator())
        let appearance = view.addItem(withTitle: "Appearance Settings…", action: #selector(showAppearanceSettings(_:)), keyEquivalent: "")
        appearance.target = self
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu
        for (title, menu) in [("Arkiv", application), ("File", file), ("Edit", edit), ("View", view), ("Go", go), ("Window", windowMenu)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu; main.addItem(item)
        }
        NSApp.mainMenu = main
    }
}

// Packaging smoke test exercises dyld and the embedded Sparkle framework without starting UI.
if CommandLine.arguments.contains("--verify-updater-bundle") {
    let expected = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/Sparkle.framework").resolvingSymlinksInPath()
    let loaded = Bundle(for: SPUStandardUpdaterController.self).bundleURL.resolvingSymlinksInPath()
    guard loaded == expected else {
        fputs("Sparkle was not loaded from the packaged app\n", stderr)
        exit(1)
    }
    let seven = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/libArkivSeven.dylib").resolvingSymlinksInPath()
    guard SevenZipBackend.loadedLibraryURL.resolvingSymlinksInPath() == seven else {
        fputs("7z engine was not loaded from the packaged app\n", stderr)
        exit(1)
    }
    print("Loaded embedded Sparkle framework and 7z engine")
    exit(0)
}

NSWindow.allowsAutomaticWindowTabbing = false
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// Info.plist sets LSUIElement, so nothing reaches the Dock until this runs.
app.setActivationPolicy(AppDelegate.launchActivationPolicy(arguments: CommandLine.arguments))
app.run()
