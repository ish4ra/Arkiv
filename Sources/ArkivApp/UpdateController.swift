import AppKit
import Sparkle

/// Small menu-facing seam lets lifecycle tests run without network or preferences writes.
protocol UpdaterMenuDriver: AnyObject {
    var checkTarget: AnyObject { get }
    var checkAction: Selector { get }
    var automaticallyChecksForUpdates: Bool { get set }
}

/// Connects Sparkle's delegate callbacks to `UpdateDeferral`. Everything not
/// implemented here is Sparkle's standard behaviour: scheduled checks report
/// neither errors nor "up to date", Remind Me Later waits for the next daily
/// check, and Skip This Version is remembered until a newer build appears.
final class SparkleUpdateDelegate: NSObject {
    private let deferral: UpdateDeferral
    init(deferral: UpdateDeferral) { self.deferral = deferral; super.init() }
}

extension SparkleUpdateDelegate: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        deferral.postponeRelaunch(installHandler)
    }
}

extension SparkleUpdateDelegate: SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Asked only for scheduled checks; Sparkle always shows manual ones.
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        deferral.shouldPresentImmediately(opportune: immediateFocus)
    }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { deferral.hold() }
    }
    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { deferral.release() }
    func standardUserDriverWillFinishUpdateSession() { deferral.release() }
}

private final class SparkleMenuDriver: UpdaterMenuDriver {
    private let delegate: SparkleUpdateDelegate // Sparkle keeps only weak references.
    private let controller: SPUStandardUpdaterController
    init(deferral: UpdateDeferral) {
        delegate = SparkleUpdateDelegate(deferral: deferral)
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: delegate)
        deferral.automaticChecksEnabled = { [weak controller] in controller?.updater.automaticallyChecksForUpdates ?? false }
        // With an update already prepared, this focuses its window and checks nothing.
        deferral.showHeldUpdate = { [weak controller] in controller?.checkForUpdates(nil) }
    }
    var checkTarget: AnyObject { controller }
    var checkAction: Selector { #selector(SPUStandardUpdaterController.checkForUpdates(_:)) }
    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }
}

/// Sparkle owns transport, signature verification, installation and relaunch.
/// Menus may exist well before an interactive session starts the updater.
final class UpdateController: NSObject, NSMenuItemValidation {
    let deferral: UpdateDeferral
    private let publicKey: () -> String?
    private let makeDriver: () -> UpdaterMenuDriver
    private var driver: UpdaterMenuDriver?
    private var checkItems: [NSMenuItem] = []
    private var automaticItems: [NSMenuItem] = []
    var onSettingsChange: (() -> Void)?

    override convenience init() {
        let deferral = UpdateDeferral()
        self.init(publicKey: { Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String },
                  deferral: deferral, makeDriver: { SparkleMenuDriver(deferral: deferral) })
    }
    init(publicKey: @escaping () -> String?, deferral: UpdateDeferral = UpdateDeferral(), makeDriver: @escaping () -> UpdaterMenuDriver) {
        self.publicKey = publicKey; self.deferral = deferral; self.makeDriver = makeDriver
        super.init()
    }

    func start() {
        guard driver == nil else { refreshMenuItems(); return }
        guard let key = publicKey(), Data(base64Encoded: key)?.count == 32 else {
            refreshMenuItems(); return
        }
        driver = makeDriver()
        refreshMenuItems()
    }

    /// Settings uses the same live Sparkle driver and consent storage as the menu.
    var automaticChecks: Bool? {
        get { driver?.automaticallyChecksForUpdates }
        set {
            guard let newValue, let driver else { return }
            driver.automaticallyChecksForUpdates = newValue
            refreshMenuItems()
        }
    }

    func checkForUpdates(_ sender: Any?) {
        guard let driver else { unconfigured(sender); return }
        NSApp.sendAction(driver.checkAction, to: driver.checkTarget, from: sender)
    }

    func addMenuItems(to menu: NSMenu) {
        checkItems.append(menu.addItem(withTitle: "Check for Updates…", action: nil, keyEquivalent: ""))
        let automatic = menu.addItem(withTitle: "Automatically Check for Updates", action: #selector(toggleAutomatic(_:)), keyEquivalent: "")
        automatic.target = self
        automaticItems.append(automatic)
        refreshMenuItems()
    }

    private func refreshMenuItems() {
        for item in checkItems {
            item.target = driver?.checkTarget ?? self
            item.action = driver?.checkAction ?? #selector(unconfigured(_:))
            // Sparkle performs its own menu validation (for example during an update).
            item.isEnabled = true
        }
        for item in automaticItems {
            item.isEnabled = driver != nil
            item.state = driver?.automaticallyChecksForUpdates == true ? .on : .off
        }
        onSettingsChange?()
    }

    @objc private func unconfigured(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Updates are not configured in this build"
        alert.informativeText = "Install a development build containing Arkiv’s update signing public key. See the updater setup documentation in the Arkiv repository."
        alert.runModal()
    }

    @objc private func toggleAutomatic(_ sender: Any?) {
        guard let driver else { return }
        driver.automaticallyChecksForUpdates.toggle()
        refreshMenuItems()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleAutomatic(_:)) {
            menuItem.state = driver?.automaticallyChecksForUpdates == true ? .on : .off
            return driver != nil
        }
        return true
    }
}
