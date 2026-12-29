import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import ArkivApp

@MainActor
final class FinderIconResolutionTests: XCTestCase {
    private let fileIcon = NSImage(size: NSSize(width: 1, height: 1))
    private let typeIcon = NSImage(size: NSSize(width: 2, height: 2))
    private let bundledIcon = NSImage(size: NSSize(width: 3, height: 3))

    private final class Probe {
        var types: [UTType] = []
        var handlerQueries: [(URL, Bool, UTType)] = []
        var bundledRequests: [UTType] = []
    }

    private func resolver(exists: Bool, custom: Bool = false, arkivDefault: Bool, bundled: Bool = true,
                          probe: Probe) -> FinderArchiveIcon {
        FinderArchiveIcon(
            fileExists: { _ in exists },
            hasCustomIcon: { _ in custom },
            contentType: { url, _ in url.pathExtension.isEmpty ? nil : UTType(filenameExtension: url.pathExtension) },
            arkivIsDefaultHandler: { url, exists, type in probe.handlerQueries.append((url, exists, type)); return arkivDefault },
            bundledDocumentIcon: { probe.bundledRequests.append($0); return bundled ? self.bundledIcon : nil },
            iconForFile: { _ in self.fileIcon },
            iconForType: { probe.types.append($0); return self.typeIcon })
    }

    /// The reported bug: Finder draws Arkiv's Seal Dark ZIP icon because Arkiv is
    /// the default app, so the panel must too, not Icon Services' system ZIP icon.
    func testArkivAsDefaultHandlerUsesBundledDocumentIcon() {
        let probe = Probe()
        let url = URL(fileURLWithPath: "/tmp/a.zip")
        let image = resolver(exists: true, arkivDefault: true, probe: probe).icon(for: url)
        XCTAssertTrue(image === bundledIcon)
        XCTAssertEqual(probe.bundledRequests, [.zip])
        XCTAssertEqual(probe.handlerQueries.map { $0.1 }, [true])
    }

    func testAnotherDefaultHandlerUsesFinderFileIcon() {
        let probe = Probe()
        XCTAssertTrue(resolver(exists: true, arkivDefault: false, probe: probe).icon(for: URL(fileURLWithPath: "/tmp/a.zip")) === fileIcon)
        XCTAssertTrue(probe.bundledRequests.isEmpty)
        XCTAssertTrue(probe.types.isEmpty)
    }

    func testCustomFileIconWinsLikeFinder() {
        let probe = Probe()
        XCTAssertTrue(resolver(exists: true, custom: true, arkivDefault: true, probe: probe).icon(for: URL(fileURLWithPath: "/tmp/a.zip")) === fileIcon)
        XCTAssertTrue(probe.handlerQueries.isEmpty)
    }

    func testTypeWithoutBundledIconFallsBackToFinderFileIcon() {
        let probe = Probe()
        XCTAssertTrue(resolver(exists: true, arkivDefault: true, bundled: false, probe: probe).icon(for: URL(fileURLWithPath: "/tmp/a.zip")) === fileIcon)
    }

    func testNewArchiveUsesArkivIconWhenArkivOpensItsType() {
        let probe = Probe()
        XCTAssertTrue(resolver(exists: false, arkivDefault: true, probe: probe).icon(for: URL(fileURLWithPath: "/tmp/a.7z")) === bundledIcon)
        XCTAssertEqual(probe.handlerQueries.map { $0.1 }, [false], "A file that does not exist yet is looked up by type")
    }

    func testNewArchiveUsesContentTypeForExtension() {
        for name in ["a.zip", "a.7z", "a.tar.zst"] {
            let probe = Probe()
            XCTAssertTrue(resolver(exists: false, arkivDefault: false, probe: probe).icon(for: URL(fileURLWithPath: "/tmp/\(name)")) === typeIcon)
            XCTAssertEqual(probe.types, [UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension)!], name)
        }
    }

    func testNewArchiveWithoutExtensionFallsBackToArchive() {
        let probe = Probe()
        XCTAssertTrue(resolver(exists: false, arkivDefault: true, probe: probe).icon(for: URL(fileURLWithPath: "/tmp/noext")) === typeIcon)
        XCTAssertEqual(probe.types, [.archive])
        XCTAssertTrue(probe.handlerQueries.isEmpty)
    }

    func testBundledIconsFollowInfoPlistDocumentTypesNotTheme() throws {
        let info = try XCTUnwrap(Self.sourceInfoPlist())
        let types = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        var requested: [String] = []
        let icons = BundledDocumentIcons(documentTypes: types, iconURL: { requested.append($0); return nil })
        XCTAssertEqual(icons.iconFileName(for: .zip), "Arkiv-ZIP.icns")
        XCTAssertEqual(icons.iconFileName(for: UTType(importedAs: "org.7-zip.7-zip-archive")), "Arkiv-7z.icns")
        XCTAssertEqual(icons.iconFileName(for: UTType(importedAs: "org.gnu.gnu-zip-tar-archive")), "Arkiv-TGZ.icns",
                       "An exact declaration wins over a type it conforms to")
        for (identifier, icon) in [
            ("public.tar-archive", "TAR"), ("com.rarlab.rar-archive", "RAR"), ("org.gnu.gnu-zip-archive", "GZIP"), ("public.bzip2-archive", "BZIP2"),
            ("org.tukaani.xz-archive", "XZ"), ("org.zstandard.zstd", "ZSTD"), ("com.facebook.zstandard-archive", "ZSTD"),
            ("com.facebook.zstandard-tar-archive", "ZSTD"), ("public.tar-bzip2-archive", "TBZ2"), ("org.tukaani.tar-xz-archive", "TXZ"),
        ] { XCTAssertEqual(icons.iconFileName(for: UTType(importedAs: identifier)), "Arkiv-\(icon).icns", identifier) }
        XCTAssertNil(icons.iconFileName(for: .plainText))
        XCTAssertNil(icons.icon(for: .zip))
        XCTAssertEqual(requested, ["Arkiv-ZIP.icns"])
    }

    private static func sourceInfoPlist() -> [String: Any]? {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return NSDictionary(contentsOf: root.appendingPathComponent("Resources/Info.plist")) as? [String: Any]
    }

    func testArkivHandlerIsMatchedByBundleIdentifier() {
        XCTAssertFalse(FinderArchiveIcon.isArkiv(nil, bundleIdentifier: "xyz.isharalakshan.arkiv"))
        XCTAssertFalse(FinderArchiveIcon.isArkiv(URL(fileURLWithPath: "/System/Applications/Utilities/Archive Utility.app"), bundleIdentifier: nil))
    }

    func testCustomIconFlagIsReadFromFinderInfo() {
        var info = [UInt8](repeating: 0, count: 32)
        XCTAssertFalse(FinderArchiveIcon.hasCustomIconFlag(finderInfo: info))
        info[8] = 0x04
        XCTAssertTrue(FinderArchiveIcon.hasCustomIconFlag(finderInfo: info))
        XCTAssertFalse(FinderArchiveIcon.hasCustomIconFlag(finderInfo: []))
        XCTAssertFalse(FinderArchiveIcon.hasCustomIconFlag(at: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")))
    }

    func testPasswordPromptIconDependsOnParent() {
        let url = URL(fileURLWithPath: "/tmp/a.zip")
        let finder = NSImage(size: NSSize(width: 9, height: 9))
        let theme = NSImage(size: NSSize(width: 4, height: 4))
        let window = NSWindow()
        let noParent = ArchivePasswordPrompt.icon(for: url, parent: nil, themeIcon: { _, _ in theme }, finderIcon: { _ in finder })
        let withParent = ArchivePasswordPrompt.icon(for: url, parent: window, themeIcon: { _, _ in theme }, finderIcon: { _ in finder })
        let fallback = ArchivePasswordPrompt.icon(for: url, parent: window, themeIcon: { _, _ in nil }, finderIcon: { _ in finder })
        XCTAssertTrue(noParent === finder)
        XCTAssertTrue(withParent === theme)
        XCTAssertTrue(fallback === finder)
    }
}
