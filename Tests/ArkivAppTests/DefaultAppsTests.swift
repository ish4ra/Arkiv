import AppKit
import UniformTypeIdentifiers
import XCTest
import ArkivFinderIntegration
import ArkivPresentation
@testable import ArkivApp

/// The types a Mac with only Arkiv installed gives each extension.
private let knownTypes: [String: String] = [
    "zip": "public.zip-archive", "7z": "org.7-zip.7-zip-archive", "rar": "com.rarlab.rar-archive", "tar": "public.tar-archive",
    "gz": "org.gnu.gnu-zip-archive", "bz2": "public.bzip2-archive", "xz": "org.tukaani.xz-archive", "zst": "org.zstandard.zstd",
    "tzst": "org.zstandard.zstd", "tgz": "org.gnu.gnu-zip-tar-archive", "tbz2": "public.tar-bzip2-archive", "tbz": "public.tar-bzip2-archive",
    "txz": "org.tukaani.tar-xz-archive",
]

@MainActor
final class DefaultAppsTests: XCTestCase {
    private let arkiv = URL(fileURLWithPath: "/Applications/Arkiv.app")
    private let other = URL(fileURLWithPath: "/Applications/Other Archiver.app")
    /// A stand-in for Launch Services: live types per extension and one handler per type.
    private final class Fake {
        var types = knownTypes
        var handlers: [String: URL] = [:]
        var calls: [String] = []
        var errors: [String: Error] = [:]
        var ignored: Set<String> = []
        /// Reads that still show the old app after an accepted change.
        var delay = 0
        private var pending: [String: (URL, Int)] = [:]
        var readOnly = false
        var pauses = 0

        func workspace(iconless: Set<String> = []) -> DefaultAppsWorkspace {
            DefaultAppsWorkspace(
                type: { self.types[$0].map { UTType(importedAs: $0) } },
                knownType: { id in knownTypes.values.contains(id) ? UTType(importedAs: id) : nil },
                handler: { type in
                    if let (url, left) = self.pending[type.identifier] {
                        if left > 0 { self.pending[type.identifier] = (url, left - 1) }
                        else { self.pending[type.identifier] = nil; self.handlers[type.identifier] = url }
                    }
                    return self.handlers[type.identifier]
                },
                setHandler: { app, type in
                    self.calls.append(type.identifier)
                    if let error = self.errors[type.identifier] { throw error }
                    if !self.ignored.contains(type.identifier) { self.pending[type.identifier] = (app, self.delay) }
                },
                bundleIdentifier: { $0.lastPathComponent == "Arkiv.app" ? "xyz.isharalakshan.arkiv" : "com.example.other" },
                hasArkivIcon: { !iconless.contains($0.identifier) },
                isReadOnlyVolume: { _ in self.readOnly },
                pause: { self.pauses += 1 })
        }
    }
    private func everythingOpensInOther() -> Fake {
        let fake = Fake()
        for type in knownTypes.values { fake.handlers[type] = other }
        return fake
    }
    private func format(_ name: String) throws -> DefaultAppFormat { try XCTUnwrap(DefaultAppFormat.all.first { $0.name == name }) }

    func testFormatsMatchInfoPlistAndFinderActions() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = try XCTUnwrap(NSDictionary(contentsOf: root.appendingPathComponent("Resources/Info.plist")) as? [String: Any])
        let documents = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        XCTAssertEqual(DefaultAppFormat.all.count, 11)
        XCTAssertEqual(Set(DefaultAppFormat.all.map(\.declaredTypes)), Set(documents.compactMap { $0["LSItemContentTypes"] as? [String] }))
        XCTAssertEqual(DefaultAppFormat.all.count, documents.count)
        XCTAssertNil(info["UTExportedTypeDeclarations"])
        let extensions = DefaultAppFormat.all.flatMap(\.extensions)
        XCTAssertEqual(Set(extensions), Set(FinderArchiveName.singleSuffixes))
        XCTAssertEqual(extensions.count, FinderArchiveName.singleSuffixes.count)
        XCTAssertEqual(Set(DefaultAppFormat.all.flatMap(\.endings)),
                       Set((FinderArchiveName.singleSuffixes + FinderArchiveName.compoundSuffixes).map { "." + $0 }))
        // The type this Mac really gives each extension must be one Arkiv covers,
        // unless another installed app's type wins (then Settings says so).
        for ext in ["zip", "tar", "gz", "bz2", "xz", "tgz", "tbz2", "tbz", "txz"] {
            let live = try XCTUnwrap(UTType(filenameExtension: ext)).identifier
            XCTAssertTrue(try XCTUnwrap(DefaultAppFormat.all.first { $0.extensions.contains(ext) }).declaredTypes.contains(live), "\(ext): \(live)")
        }
    }

    func testStatusReadsOnlyAndNamesTheCurrentApp() throws {
        let fake = everythingOpensInOther()
        fake.handlers["public.zip-archive"] = arkiv
        fake.handlers["public.tar-archive"] = nil
        let apps = DefaultApps(application: arkiv, workspace: fake.workspace())
        XCTAssertTrue(apps.status(try format("ZIP")).isDefault)
        XCTAssertEqual(apps.status(try format("ZIP")).summary, "Opens in Arkiv")
        XCTAssertEqual(apps.status(try format("RAR")).summary, "Opens in Other Archiver")
        XCTAssertEqual(apps.status(try format("TAR")).summary, "No default app")
        XCTAssertEqual(DefaultApps.summary(apps.statuses()), "Arkiv is the default for 1 of 11 formats")
        XCTAssertEqual(fake.calls, [])
    }

    func testMakingEveryFormatDefaultVerifiesEachOne() async throws {
        let fake = everythingOpensInOther()
        fake.delay = 3
        let apps = DefaultApps(application: arkiv, workspace: fake.workspace())
        for format in DefaultAppFormat.all {
            let outcome = await apps.makeDefault(format)
            XCTAssertNil(outcome.problem, format.name)
            XCTAssertTrue(outcome.status.isDefault, format.name)
            XCTAssertNil(outcome.status.iconNote)
        }
        XCTAssertEqual(Set(fake.calls), Set(knownTypes.values))
        XCTAssertEqual(fake.calls.count, Set(knownTypes.values).count, "Each type is asked for once")
        XCTAssertGreaterThan(fake.pauses, 0, "Waits briefly for Launch Services to catch up")
        XCTAssertEqual(DefaultApps.summary(apps.statuses()), "Arkiv is the default for all 11 formats")
        _ = await apps.makeDefault(try format("ZIP"))
        XCTAssertEqual(fake.calls.count, Set(knownTypes.values).count, "Nothing is changed again once Arkiv is the default")
    }

    /// Another archiver's own type for `.rar` wins on this Mac.
    func testCompetingTypeAndArkivTypeAreBothChanged() async throws {
        let fake = everythingOpensInOther()
        fake.types["rar"] = "com.example.other.rar"
        fake.handlers["com.example.other.rar"] = other
        fake.types["tzst"] = "com.facebook.zstandard-tar-archive"
        fake.handlers["com.facebook.zstandard-tar-archive"] = other
        let apps = DefaultApps(application: arkiv, workspace: fake.workspace(iconless: ["com.example.other.rar"]))
        let rar = await apps.makeDefault(try format("RAR"))
        XCTAssertEqual(fake.calls, ["com.example.other.rar", "com.rarlab.rar-archive"])
        XCTAssertNil(rar.problem)
        XCTAssertEqual(rar.status.iconNote, ".rar uses a type from another app, so Finder may not show Arkiv’s icon.")
        fake.calls = []
        XCTAssertEqual(apps.status(try format("Zstandard")).handlers.map(\.isArkiv), [false, false])
        let zstd = await apps.makeDefault(try format("Zstandard"))
        XCTAssertEqual(fake.calls, ["org.zstandard.zstd", "com.facebook.zstandard-tar-archive"])
        XCTAssertNil(zstd.problem)
        // Split handlers are shown per extension, never as one app.
        fake.handlers["org.zstandard.zstd"] = other
        XCTAssertEqual(apps.status(try format("Zstandard")).summary, "Opens in Other Archiver (.zst), Arkiv (.tzst)")
        XCTAssertFalse(apps.status(try format("Zstandard")).isDefault)
    }

    func testFailuresAreReportedHonestly() async throws {
        let fake = everythingOpensInOther()
        fake.errors["public.zip-archive"] = NSError(domain: NSCocoaErrorDomain, code: 256, userInfo: [NSLocalizedDescriptionKey: "The file couldn’t be opened."])
        fake.errors["public.tar-archive"] = NSError(domain: NSCocoaErrorDomain, code: 256, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -128)])
        fake.ignored = ["com.rarlab.rar-archive"]
        let apps = DefaultApps(application: arkiv, workspace: fake.workspace())
        var outcomes: [DefaultApps.Outcome] = []
        for format in DefaultAppFormat.all { outcomes.append(await apps.makeDefault(format)) }
        XCTAssertEqual(outcomes.filter { $0.problem != nil }.map(\.status.format.name), ["ZIP", "RAR", "TAR"], "One failure does not stop the rest")
        XCTAssertEqual(outcomes[0].problem, "macOS refused the change: The file couldn’t be opened. (NSCocoaErrorDomain 256)")
        XCTAssertEqual(outcomes[2].problem, "macOS accepted the request but did not change the app.", "An unchanged handler is never success")
        XCTAssertEqual(outcomes[3].problem, "You kept the current app.")
        let (text, failed) = DefaultAppsPane.message(outcomes)
        XCTAssertTrue(failed)
        XCTAssertTrue(text.contains("RAR was not changed. Opens in Other Archiver. macOS accepted the request but did not change the app."), text)
        XCTAssertFalse(text.components(separatedBy: "\n")[0].contains(" ZIP"), text)

        // An error about a type that no file on this Mac has is not the format's failure.
        let foreign = everythingOpensInOther()
        foreign.types["rar"] = "com.example.other.rar"
        foreign.errors["com.rarlab.rar-archive"] = NSError(domain: NSCocoaErrorDomain, code: 256)
        let rar = await DefaultApps(application: arkiv, workspace: foreign.workspace()).makeDefault(try format("RAR"))
        XCTAssertNil(rar.problem)
    }

    func testDecliningStopsAskingAndPartialChangesAreSaid() async throws {
        let cancelled = NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
        let fake = everythingOpensInOther()
        fake.types["rar"] = "com.example.other.rar"
        fake.errors["com.example.other.rar"] = cancelled
        let rar = await DefaultApps(application: arkiv, workspace: fake.workspace()).makeDefault(try format("RAR"))
        XCTAssertEqual(fake.calls, ["com.example.other.rar"], "One refusal answers for the whole format")
        XCTAssertEqual(rar.problem, "You kept the current app.")
        XCTAssertTrue(DefaultAppsPane.message([rar]).text.hasPrefix("RAR was not changed."))

        let split = everythingOpensInOther()
        split.types["tzst"] = "com.facebook.zstandard-tar-archive"
        split.handlers["com.facebook.zstandard-tar-archive"] = other
        split.errors["com.facebook.zstandard-tar-archive"] = cancelled
        let zstd = await DefaultApps(application: arkiv, workspace: split.workspace()).makeDefault(try format("Zstandard"))
        XCTAssertEqual(DefaultAppsPane.message([zstd]).text.components(separatedBy: "\n")[0],
                       "Zstandard was only partly changed. Opens in Arkiv (.zst), Other Archiver (.tzst). You kept the current app.")
    }

    func testDiskImageAndTranslocatedCopiesAreRefused() async throws {
        let fake = everythingOpensInOther()
        for (path, readOnly, refused) in [("/private/var/folders/x/AppTranslocation/ABC/d/Arkiv.app", false, true), ("/Volumes/Arkiv/Arkiv.app", true, true),
                                          ("/Volumes/External/Applications/Arkiv.app", false, false), ("/Applications/Arkiv.app", false, false)] {
            fake.readOnly = readOnly; fake.calls = []
            let apps = DefaultApps(application: URL(fileURLWithPath: path), workspace: fake.workspace())
            XCTAssertEqual(apps.locationProblem != nil, refused, path)
            guard refused else { continue }
            let outcome = await apps.makeDefault(try format("ZIP"))
            XCTAssertNotNil(outcome.problem)
            XCTAssertEqual(fake.calls, [], path)
        }
    }

    // MARK: Settings

    private func settings(_ fake: Fake, iconless: Set<String> = []) throws -> SettingsWindowController {
        _ = NSApplication.shared
        let name = "Arkiv.DefaultApps.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let controller = SettingsWindowController(preferences: AppPreferences(defaults: defaults), recents: RecentArchives(urls: { [] }, note: { _ in }, clear: {}),
            updates: UpdateController(publicKey: { nil }, makeDriver: { fatalError("Keyless build") }), showFinder: {})
        controller.defaultApps = DefaultApps(application: arkiv, workspace: fake.workspace(iconless: iconless))
        controller.finderEnabled = { false }
        return controller
    }

    func testOnlyClicksChangeDefaults() async throws {
        let fake = everythingOpensInOther()
        let controller = try settings(fake)
        defer { controller.close() }
        controller.present()
        XCTAssertEqual(controller.defaultAppSummary.stringValue, "Arkiv is not the default for any format")
        for pane in SettingsWindowController.Pane.allCases where pane != .documentIcons { controller.select(pane) }
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        controller.manageDefaultApps(nil)
        XCTAssertEqual(controller.selectedPane, .defaultApps)
        let pane = controller.defaultAppsPane
        XCTAssertEqual(pane.formatButtons.count, 11)
        XCTAssertTrue(pane.formatButtons.allSatisfy { $0.isEnabled && $0.title == "Set as Default" })
        XCTAssertEqual(fake.calls, [], "Opening and browsing Settings never changes a default app")

        // Someone changes RAR in Finder; the open pane catches up when it is key again.
        fake.handlers["com.rarlab.rar-archive"] = arkiv
        controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        XCTAssertEqual(pane.formatButtons[2].title, "Default")
        XCTAssertFalse(pane.formatButtons[2].isEnabled)
        XCTAssertEqual(pane.formatDetails[2].stringValue, "Opens in Arkiv")

        XCTAssertTrue(pane.formatButtons.allSatisfy { $0.target === pane && $0.action == #selector(DefaultAppsPane.setOne(_:)) })
        pane.setOne(pane.formatButtons[0])
        XCTAssertFalse(pane.setAllButton.isEnabled, "One change at a time")
        await pane.change?.value
        XCTAssertEqual(fake.calls, ["public.zip-archive"], "A format's button changes only that format")
        XCTAssertEqual(pane.result.stringValue, "Arkiv now opens ZIP.")
        XCTAssertFalse(pane.result.isHidden)

        fake.calls = []; fake.ignored = ["public.tar-archive"]
        pane.setAllButton.performClick(nil)
        await pane.change?.value
        XCTAssertEqual(Set(fake.calls), Set(knownTypes.values).subtracting(["public.zip-archive", "com.rarlab.rar-archive"]))
        XCTAssertTrue(pane.result.stringValue.contains("TAR was not changed. Opens in Other Archiver."), pane.result.stringValue)
        XCTAssertEqual(pane.summary.stringValue, "Arkiv is the default for 10 of 11 formats")
        XCTAssertTrue(pane.setAllButton.isEnabled)
        XCTAssertTrue(pane.formatButtons[3].isEnabled)
        fake.ignored = []
        pane.setAllButton.performClick(nil)
        await pane.change?.value
        XCTAssertFalse(pane.setAllButton.isEnabled)
        XCTAssertEqual(pane.result.stringValue, "Arkiv now opens TAR.")
        controller.select(.general)
        XCTAssertEqual(controller.defaultAppSummary.stringValue, "Arkiv is the default for all 11 formats")
    }

    func testPaneExplainsIconsAndRefusesDiskImages() throws {
        for fact in ["Arkiv never restarts Finder or clears its caches", ".tar.gz shows the GZIP icon in Finder and the TAR.GZ icon inside Arkiv", "Change All"] {
            XCTAssertTrue(DefaultAppsPane.footnote.contains(fact), fact)
        }
        let fake = everythingOpensInOther()
        fake.readOnly = true
        let pane = DefaultAppsPane(apps: DefaultApps(application: URL(fileURLWithPath: "/Volumes/Arkiv/Arkiv.app"), workspace: fake.workspace()))
        pane.setAllButton.performClick(nil)
        XCTAssertNil(pane.change)
        XCTAssertEqual(fake.calls, [])
        XCTAssertTrue(pane.result.stringValue.hasPrefix("Move Arkiv to the Applications folder"))
    }
}
