import AppKit
import Sparkle
import XCTest
@testable import ArkivApp

private final class TestUpdaterDriver: NSObject, UpdaterMenuDriver {
    var automaticallyChecksForUpdates = true
    var checks = 0
    var checkTarget: AnyObject { self }
    var checkAction: Selector { #selector(checkForUpdates(_:)) }
    @objc func checkForUpdates(_ sender: Any?) { checks += 1 }
}

final class UpdateControllerTests: XCTestCase {
    // Public-key-shaped test data only; never an update signing private key.
    private let publicKey = Data(repeating: 1, count: 32).base64EncodedString()

    @MainActor
    func testMenuCreatedBeforeStartBecomesLiveWithoutRebuilding() async {
        _ = NSApplication.shared
        let driver = TestUpdaterDriver()
        var starts = 0
        let updates = UpdateController(publicKey: { self.publicKey }, makeDriver: { starts += 1; return driver })
        let menu = NSMenu()
        updates.addMenuItems(to: menu)
        let check = menu.items[0], automatic = menu.items[1]
        XCTAssertEqual(starts, 0)
        XCTAssertTrue(check.target === updates)
        XCTAssertFalse(updates.validateMenuItem(automatic))
        updates.start()
        XCTAssertTrue(menu.items[0] === check)
        XCTAssertTrue(check.target === driver)
        XCTAssertEqual(check.action, driver.checkAction)
        XCTAssertTrue(automatic.isEnabled)
        XCTAssertEqual(automatic.state, .on)
        XCTAssertTrue(NSApp.sendAction(check.action!, to: check.target, from: check))
        XCTAssertEqual(driver.checks, 1)
        XCTAssertTrue(NSApp.sendAction(automatic.action!, to: automatic.target, from: automatic))
        XCTAssertFalse(driver.automaticallyChecksForUpdates)
        XCTAssertEqual(automatic.state, .off)
        driver.automaticallyChecksForUpdates = true
        XCTAssertTrue(updates.validateMenuItem(automatic))
        XCTAssertEqual(automatic.state, .on)
        updates.start()
        XCTAssertEqual(starts, 1, "Interactive reopen must not create another Sparkle controller")
    }

    @MainActor
    func testStartBeforeMenuAndAdditionalMenusUseCurrentDriver() async {
        let driver = TestUpdaterDriver()
        let updates = UpdateController(publicKey: { self.publicKey }, makeDriver: { driver })
        updates.start()
        for _ in 0..<2 {
            let menu = NSMenu(); updates.addMenuItems(to: menu)
            XCTAssertTrue(menu.items[0].target === driver)
            XCTAssertEqual(menu.items[1].state, .on)
        }
    }

    @MainActor
    func testKeylessAndInvalidKeyBuildsStayUnconfigured() async {
        for key in [nil, "", "invalid", Data(repeating: 0, count: 31).base64EncodedString()] as [String?] {
            var starts = 0
            let updates = UpdateController(publicKey: { key }, makeDriver: { starts += 1; return TestUpdaterDriver() })
            let menu = NSMenu(); updates.addMenuItems(to: menu)
            let originalAction = menu.items[0].action
            updates.start()
            XCTAssertEqual(starts, 0)
            XCTAssertTrue(menu.items[0].target === updates)
            XCTAssertEqual(menu.items[0].action, originalAction)
            XCTAssertFalse(menu.items[1].isEnabled)
            XCTAssertEqual(menu.items[1].state, .off)
        }
    }

    @MainActor
    func testInteractiveColdLaunchAndBackgroundLaunchThenReopen() async throws {
        _ = NSApplication.shared
        for background in [false, true] {
            let oldMenu = NSApp.mainMenu
            let oldWindowsMenu = NSApp.windowsMenu
            let before = Set(NSApp.windows.map(ObjectIdentifier.init))
            let driver = TestUpdaterDriver()
            var starts = 0
            let updates = UpdateController(publicKey: { self.publicKey }, makeDriver: { starts += 1; return driver })
            let delegate = AppDelegate(updates: updates,
                launchArguments: background ? ["Arkiv", "--finder-action"] : ["Arkiv"], presentFinderSetup: {})
            defer {
                NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) }.forEach { $0.close() }
                NSApp.mainMenu = oldMenu; NSApp.windowsMenu = oldWindowsMenu
            }
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            let menu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
            let check = try XCTUnwrap(menu.items.first { $0.title == "Check for Updates…" })
            let automatic = try XCTUnwrap(menu.items.first { $0.title == "Automatically Check for Updates" })
            if background {
                XCTAssertEqual(starts, 0)
                XCTAssertTrue(check.target === updates)
                XCTAssertFalse(automatic.isEnabled)
                XCTAssertFalse(NSApp.windows.contains { !before.contains(ObjectIdentifier($0)) && $0.windowController is BrowserWindowController })
                XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
            }
            XCTAssertEqual(starts, 1)
            XCTAssertTrue(check.target === driver)
            XCTAssertTrue(automatic.isEnabled)
            XCTAssertEqual(automatic.state, .on)
            XCTAssertTrue(NSApp.sendAction(check.action!, to: check.target, from: check))
            XCTAssertEqual(driver.checks, 1)
            XCTAssertTrue(delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true))
            XCTAssertEqual(starts, 1)
        }
    }

    /// A deferral with controllable conditions and no timer.
    private final class Conditions {
        var busy = false, onboarding = false, active = true, automatic = true
        var shown = 0
        let deferral = UpdateDeferral(usesTimer: false)
        init() {
            deferral.isWorkInProgress = { [unowned self] in self.busy }
            deferral.isOnboardingVisible = { [unowned self] in self.onboarding }
            deferral.isAppActive = { [unowned self] in self.active }
            deferral.automaticChecksEnabled = { [unowned self] in self.automatic }
            deferral.showHeldUpdate = { [unowned self] in self.shown += 1 }
        }
        /// What Sparkle does when a scheduled check finds an update.
        func find(opportune: Bool) -> Bool {
            let immediate = deferral.shouldPresentImmediately(opportune: opportune)
            if !immediate { deferral.hold() }
            return immediate
        }
        func activate() { deferral.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification)) }
    }

    @MainActor
    func testScheduledUpdateAppearsAtOnceOnlyAtAnOpportuneUnblockedMoment() async {
        let conditions = Conditions()
        XCTAssertTrue(conditions.find(opportune: true))
        XCTAssertFalse(conditions.deferral.isHoldingUpdate)
        XCTAssertFalse(conditions.deferral.needsPolling)
        conditions.busy = true
        XCTAssertFalse(conditions.deferral.shouldPresentImmediately(opportune: true))
        conditions.busy = false; conditions.onboarding = true
        XCTAssertFalse(conditions.deferral.shouldPresentImmediately(opportune: true))
    }

    @MainActor
    func testScheduledUpdateWaitsForWorkAndOnboardingThenShowsOnce() async {
        let conditions = Conditions()
        conditions.busy = true; conditions.onboarding = true
        XCTAssertFalse(conditions.find(opportune: true))
        XCTAssertTrue(conditions.deferral.needsPolling)
        conditions.deferral.reevaluate()
        conditions.busy = false
        conditions.deferral.reevaluate()
        XCTAssertEqual(conditions.shown, 0, "Finder setup is still open")
        conditions.onboarding = false
        conditions.deferral.reevaluate()
        XCTAssertEqual(conditions.shown, 1)
        XCTAssertFalse(conditions.deferral.needsPolling)
        conditions.activate(); conditions.deferral.reevaluate()
        XCTAssertEqual(conditions.shown, 1, "A shown update must not come back")
    }

    @MainActor
    func testUpdateFoundMidUseWaitsForNextActivation() async {
        let conditions = Conditions()
        XCTAssertFalse(conditions.find(opportune: false))
        XCTAssertFalse(conditions.deferral.needsPolling, "Nothing to poll while waiting for the user to return")
        conditions.deferral.reevaluate()
        XCTAssertEqual(conditions.shown, 0)
        conditions.activate()
        XCTAssertEqual(conditions.shown, 0, "The archive being opened gets to start first")
        conditions.busy = true
        conditions.deferral.reevaluate()
        XCTAssertEqual(conditions.shown, 0)
        conditions.busy = false; conditions.active = false
        conditions.deferral.reevaluate()
        XCTAssertEqual(conditions.shown, 0, "Must not pull Arkiv in front of another app")
        XCTAssertFalse(conditions.deferral.needsPolling)
        conditions.active = true; conditions.activate()
        conditions.deferral.reevaluate()
        XCTAssertEqual(conditions.shown, 1)
    }

    @MainActor
    func testOptingOutOrAnsweringDropsAHeldUpdate() async {
        let optedOut = Conditions()
        optedOut.busy = true
        XCTAssertFalse(optedOut.find(opportune: true))
        optedOut.automatic = false; optedOut.busy = false
        optedOut.deferral.reevaluate()
        XCTAssertEqual(optedOut.shown, 0)
        XCTAssertFalse(optedOut.deferral.isHoldingUpdate)

        // A manual check shows the held update itself; Sparkle then reports attention.
        let answered = Conditions()
        answered.busy = true
        XCTAssertFalse(answered.find(opportune: true))
        SparkleUpdateDelegate(deferral: answered.deferral).standardUserDriverDidReceiveUserAttention(forUpdate: .empty())
        answered.busy = false
        answered.deferral.reevaluate()
        XCTAssertEqual(answered.shown, 0)
        XCTAssertFalse(answered.deferral.needsPolling)
    }

    @MainActor
    func testRelaunchWaitsForRunningWorkAndHappensOnce() async {
        let conditions = Conditions()
        var installs = 0
        XCTAssertFalse(conditions.deferral.postponeRelaunch { installs += 1 }, "Idle: Sparkle relaunches normally")
        conditions.busy = true
        XCTAssertTrue(conditions.deferral.postponeRelaunch { installs += 1 })
        conditions.deferral.reevaluate()
        XCTAssertEqual(installs, 0)
        XCTAssertTrue(conditions.deferral.needsPolling)
        conditions.busy = false
        conditions.deferral.reevaluate(); conditions.deferral.reevaluate()
        XCTAssertEqual(installs, 1)
        XCTAssertFalse(conditions.deferral.needsPolling)
    }

    @MainActor
    func testTimerShowsHeldUpdateWithoutFurtherEvents() async {
        let deferral = UpdateDeferral()
        var busy = true
        let shown = expectation(description: "Held update shown")
        deferral.isWorkInProgress = { busy }
        deferral.isAppActive = { true }
        deferral.showHeldUpdate = { shown.fulfill() }
        XCTAssertFalse(deferral.shouldPresentImmediately(opportune: true))
        deferral.hold()
        busy = false
        await fulfillment(of: [shown], timeout: 10)
        XCTAssertFalse(deferral.needsPolling)
    }

    /// Sparkle's callbacks are optional, so a misspelt one compiles but is never called.
    @MainActor
    func testSparkleDelegateImplementsTheExactCallbacks() async {
        let conditions = Conditions()
        let delegate = SparkleUpdateDelegate(deferral: conditions.deferral)
        for name in ["updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:",
                     "supportsGentleScheduledUpdateReminders",
                     "standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:",
                     "standardUserDriverWillHandleShowingUpdate:forUpdate:state:",
                     "standardUserDriverDidReceiveUserAttentionForUpdate:",
                     "standardUserDriverWillFinishUpdateSession"] {
            XCTAssertTrue(delegate.responds(to: NSSelectorFromString(name)), name)
        }
        // Vetoing checks would silently use up the daily interval, and block manual checks.
        XCTAssertFalse(delegate.responds(to: NSSelectorFromString("updater:mayPerformUpdateCheck:error:")))
        XCTAssertTrue(delegate.standardUserDriverShouldHandleShowingScheduledUpdate(.empty(), andInImmediateFocus: true))
        conditions.busy = true
        XCTAssertFalse(delegate.standardUserDriverShouldHandleShowingScheduledUpdate(.empty(), andInImmediateFocus: true))
    }

    /// Uses the real Sparkle settings of a throwaway bundle. The updater is never started, so nothing is requested.
    @MainActor
    func testAutomaticChecksDefaultOnDailyAndOptOutPersistsInSparkle() async throws {
        let identifier = "xyz.isharalakshan.arkiv.tests.\(UUID().uuidString)"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(identifier + ".app")
        let contents = root.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: identifier)
        }
        let info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleVersion": "3", "CFBundleName": "Test",
            "CFBundlePackageType": "APPL", "SUEnableAutomaticChecks": true, "SUScheduledCheckInterval": 86400,
            "SUAllowsAutomaticUpdates": false]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: root))
        func makeUpdater() -> SPUUpdater {
            SPUUpdater(hostBundle: bundle, applicationBundle: bundle,
                       userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: nil), delegate: nil)
        }
        let first = makeUpdater()
        XCTAssertTrue(first.automaticallyChecksForUpdates)
        XCTAssertEqual(first.updateCheckInterval, 86400)
        XCTAssertFalse(first.allowsAutomaticUpdates)
        XCTAssertFalse(first.automaticallyDownloadsUpdates)
        first.automaticallyChecksForUpdates = false
        XCTAssertFalse(makeUpdater().automaticallyChecksForUpdates, "An opt-out must survive relaunch and later builds")
    }

    @MainActor
    func testAppReportsOnboardingAndSheetsWhileManualChecksStillWork() async throws {
        _ = NSApplication.shared
        let oldMenu = NSApp.mainMenu, oldWindowsMenu = NSApp.windowsMenu
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        let driver = TestUpdaterDriver()
        let updates = UpdateController(publicKey: { self.publicKey }, makeDriver: { driver })
        let delegate = AppDelegate(updates: updates, launchArguments: ["Arkiv"], presentFinderSetup: {})
        defer {
            NSApp.windows.filter { !before.contains(ObjectIdentifier($0)) }.forEach { $0.orderOut(nil) }
            NSApp.mainMenu = oldMenu; NSApp.windowsMenu = oldWindowsMenu
        }
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        XCTAssertFalse(updates.deferral.isWorkInProgress())
        XCTAssertFalse(updates.deferral.isOnboardingVisible())

        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        let finder = try XCTUnwrap(menu.items.first { $0.title == "Finder Integration…" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(finder.action), to: finder.target, from: finder))
        XCTAssertTrue(updates.deferral.isOnboardingVisible())
        XCTAssertFalse(updates.deferral.shouldPresentImmediately(opportune: true))
        let check = try XCTUnwrap(menu.items.first { $0.title == "Check for Updates…" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(check.action), to: check.target, from: check))
        XCTAssertEqual(driver.checks, 1, "Manual checks never wait")
        // Ordered out rather than closed: closing records a dismissal in the real preferences.
        NSApp.windows.first { $0.windowController is FinderSetupWindowController && $0.isVisible }?.orderOut(nil)
        XCTAssertFalse(updates.deferral.isOnboardingVisible())

        let browser = try XCTUnwrap(NSApp.windows.first {
            !before.contains(ObjectIdentifier($0)) && $0.windowController is BrowserWindowController })
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        browser.beginSheet(sheet)
        XCTAssertTrue(updates.deferral.isWorkInProgress())
        browser.endSheet(sheet)
        sheet.orderOut(nil)
    }
}
