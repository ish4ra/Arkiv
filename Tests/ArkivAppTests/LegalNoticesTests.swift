import AppKit
import XCTest
@testable import ArkivApp

private final class LegalNoticesUpdaterDriver: NSObject, UpdaterMenuDriver {
    var automaticallyChecksForUpdates = false
    var checkTarget: AnyObject { self }
    var checkAction: Selector { #selector(check(_:)) }
    @objc func check(_ sender: Any?) {}
}

final class LegalNoticesTests: XCTestCase {
    @MainActor
    func testApplicationMenuOffersAboutAndLicences() throws {
        _ = NSApplication.shared
        let oldMenu = NSApp.mainMenu
        let oldWindowsMenu = NSApp.windowsMenu
        defer { NSApp.mainMenu = oldMenu; NSApp.windowsMenu = oldWindowsMenu }
        let updates = UpdateController(publicKey: { Data(repeating: 1, count: 32).base64EncodedString() }, makeDriver: { LegalNoticesUpdaterDriver() })
        let delegate = AppDelegate(updates: updates, launchArguments: ["Arkiv", "--finder-action"], presentFinderSetup: {})
        delegate.buildMenus()
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        let about = try XCTUnwrap(menu.items.first { $0.title == "About Arkiv" })
        XCTAssertTrue(about.target === delegate)
        XCTAssertEqual(about.action, #selector(AppDelegate.showAbout(_:)))
        let legal = try XCTUnwrap(menu.items.first { $0.title == "Licences and Acknowledgements…" })
        XCTAssertTrue(legal.target === delegate)
        XCTAssertEqual(legal.action, #selector(AppDelegate.showLegalNotices(_:)))
        XCTAssertEqual(menu.index(of: legal), menu.index(of: about) + 1)
    }

    @MainActor
    func testCreditsStateLicenceAndLinkSource() {
        let credits = LegalNotices.credits()
        XCTAssertTrue(credits.string.contains("GNU General Public License, version 3 or (at your option) any later version"))
        XCTAssertTrue(credits.string.contains("GPL-3.0-or-later"))
        XCTAssertTrue(credits.string.contains("ABSOLUTELY NO WARRANTY"))
        for component in ["7-Zip (LGPL-2.1-or-later)", "Zstandard (BSD)", "Sparkle (MIT)", "libarchive"] {
            XCTAssertTrue(credits.string.contains(component), component)
        }
        var links: [URL] = []
        credits.enumerateAttribute(.link, in: NSRange(location: 0, length: credits.length)) { value, _, _ in
            if let url = value as? URL { links.append(url) }
        }
        XCTAssertEqual(links, [LegalNotices.sourceURL])
        let color = credits.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(color, NSColor.labelColor)
    }

    func testPackagedNoticeLookupRequiresAReadableFile() throws {
        let resources = FileManager.default.temporaryDirectory.appendingPathComponent("ArkivLegal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: resources) }
        XCTAssertNil(LegalNotices.resource(LegalNotices.noticesFile, in: resources))
        XCTAssertNil(LegalNotices.resource(LegalNotices.noticesFile, in: nil))
        let notices = resources.appendingPathComponent(LegalNotices.noticesFile)
        try Data("notices".utf8).write(to: notices)
        XCTAssertEqual(LegalNotices.resource(LegalNotices.noticesFile, in: resources)?.standardizedFileURL, notices.standardizedFileURL)
    }
}
