import Foundation
import XCTest
@testable import ArkivFinderIntegration

final class FinderArchiveNameTests: XCTestCase {
    /// Every supported file name and the folder "Extract to …" creates for it.
    static let supported: [(name: String, folder: String)] = [
        ("a.zip", "a"), ("a.tar", "a"), ("a.7z", "a"), ("a.rar", "a"),
        ("a.gz", "a"), ("a.bz2", "a"), ("a.xz", "a"), ("a.zst", "a"),
        ("a.tgz", "a"), ("a.tbz2", "a"), ("a.tbz", "a"), ("a.txz", "a"), ("a.tzst", "a"),
        ("a.tar.gz", "a"), ("a.tar.bz2", "a"), ("a.tar.xz", "a"), ("a.tar.zst", "a"),
        ("a.part1.rar", "a"), ("a.part01.rar", "a"), ("a.part001.rar", "a"), ("a.part0001.rar", "a"), ("a.part12.rar", "a"),
        ("a.7z.001", "a"), ("a.7z.002", "a"), ("a.7z.0123", "a"), ("a.7z.1", "a"),
        // Only the archive suffix goes; the rest of the name stays.
        ("photo.jpg.gz", "photo.jpg"), ("database.sql.zst", "database.sql"), ("Sparkle-2.10.0.tar.xz", "Sparkle-2.10.0"),
        ("v1.2.part3.rar", "v1.2"), ("backup.tar.7z.001", "backup.tar"), ("a.tar.zip", "a.tar"), ("a.zip.gz", "a.zip"),
        ("日本語 🦊.tar.gz", "日本語 🦊"), ("e\u{301}.part1.rar", "e\u{301}"),
        // Not volume names, so only `.rar` goes.
        ("a.part12345.rar", "a.part12345"), ("a.part.rar", "a.part"), ("part1.rar", "part1"), ("a.parts1.rar", "a.parts1"),
        ("a.part1x.rar", "a.part1x"),
    ]
    static let unsupported = [
        "a.txt", "a", "a.r00", "a.r01", "a.z01", "a.zip.001", "a.001", "a.rar.001", "a.7z.", "a.7z.00a", "a.7z.001.txt", "a.7z001",
        "a.7z.00\u{661}", // An Arabic-Indic digit is not a volume number.
        "zip", "rar", ".zip", ".rar", ".gz", ".7z", ".7z.001", "a.zip ", "a.zip.txt", "a.tar.lz", "a.lzma", "a.dmg", "a.jar", "a.zipx", "a.gzip",
    ]

    func testEveryFormatAndLetterCaseGivesItsFolderName() {
        for (name, folder) in Self.supported {
            let url = URL(fileURLWithPath: "/Users/test/Downloads").appendingPathComponent(name)
            XCTAssertEqual(FinderArchiveName.stem(of: name), folder, name)
            XCTAssertTrue(FinderHandoff.isArchiveURL(url), name)
            XCTAssertEqual(FinderHandoff.folderName(for: url), folder, name)
            XCTAssertEqual(FinderArchiveName.stem(of: name.uppercased()), folder.uppercased(), name.uppercased())
            XCTAssertEqual(FinderArchiveName.stem(of: name.capitalized), String(name.capitalized.prefix(folder.count)), name.capitalized)
        }
    }

    func testUnsupportedNamesAreRejected() {
        for name in Self.unsupported {
            XCTAssertNil(FinderArchiveName.stem(of: name), name)
            XCTAssertFalse(FinderHandoff.isArchiveURL(URL(fileURLWithPath: "/tmp").appendingPathComponent(name)), name)
        }
    }

    func testNamesThatAreOnlySuffixesStillGiveUsableFolders() {
        XCTAssertEqual(FinderHandoff.folderName(for: URL(fileURLWithPath: "/tmp/.tar.gz")), "tar")
        XCTAssertEqual(FinderHandoff.folderName(for: URL(fileURLWithPath: "/tmp/..tar.gz")), "Archive")
        XCTAssertEqual(FinderHandoff.folderName(for: URL(fileURLWithPath: "/tmp/..part1.rar")), "Archive")
    }

    func testEverySuffixKeepsSanitizingAndTheByteLimit() {
        let suffixes = FinderArchiveName.singleSuffixes + FinderArchiveName.compoundSuffixes + ["part1.rar", "part0001.rar", "7z.001"]
        for suffix in suffixes {
            XCTAssertEqual(FinderHandoff.folderName(for: URL(fileURLWithPath: "/tmp/..a:b\nc. .\(suffix)")), "a_b_c", suffix)
            let long = FinderHandoff.folderName(for: URL(fileURLWithPath: "/tmp/" + String(repeating: "界", count: 100) + "." + suffix))
            XCTAssertEqual(long, String(repeating: "界", count: 60), suffix)
        }
    }

    /// The published coverage table decides which names Finder must accept, so a
    /// format the engine supports can no longer be missing from Finder actions.
    func testEveryRowOfTheCoverageTableAgrees() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("docs/format-icon-coverage.json")))
        let rows = try XCTUnwrap((json as? [String: Any])?["rows"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(rows.count, 25)
        for row in rows {
            let name = try XCTUnwrap(row["name"] as? String), status = try XCTUnwrap(row["status"] as? String)
            XCTAssertEqual(FinderArchiveName.isSupported(name), ["supported", "finder-limited"].contains(status), name)
        }
    }

    func testMenuSelectionAndRelayOfferEveryFormat() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        for name in Self.supported.map(\.name) {
            let archive = home.appendingPathComponent(name)
            try Data().write(to: archive)
            defer { try? FileManager.default.removeItem(at: archive) }
            XCTAssertEqual(FinderHandoff.selection([archive], within: home)?.lastPathComponent, name)
            for command in FinderCommand.allCases {
                var delivered: FinderHandoff?
                FinderActionRelay(home: home, extensionURL: URL(fileURLWithPath: "/Applications/Arkiv.app/Contents/PlugIns/ArkivFinderSync.appex"),
                                  identifier: { _ in "xyz.isharalakshan.arkiv" },
                                  transport: { url, _, done in delivered = try? FinderHandoff(url: url); done(nil) },
                                  failure: { XCTFail("\(name): \($0)") })
                    .perform(tag: command.menuTag, selectedURLs: [archive])
                XCTAssertEqual(delivered?.command, command, name)
                XCTAssertEqual(delivered?.archive.lastPathComponent, name)
            }
        }
    }

    func testSelectionRulesHoldForNewFormats() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        for suffix in ["rar", "tar.gz", "7z.001"] {
            let archive = home.appendingPathComponent("real." + suffix)
            try Data().write(to: archive)
            let link = home.appendingPathComponent("link." + suffix), folder = home.appendingPathComponent("folder." + suffix)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: archive)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            XCTAssertNil(FinderHandoff.selection([link], within: home), suffix)
            XCTAssertNil(FinderHandoff.selection([folder], within: home), suffix)
            XCTAssertNil(FinderHandoff.selection([archive, archive], within: home), suffix)
            XCTAssertNil(FinderHandoff.selection([archive], within: home.appendingPathComponent("folder." + suffix)), suffix)
            for value in ["https://host/a.\(suffix)", "file://remote/a.\(suffix)", "file:///tmp/a.\(suffix)?x=1",
                          "file:///tmp/a.\(suffix)#x", "file:///tmp/a%00.\(suffix)"] {
                XCTAssertThrowsError(try FinderHandoff(command: .open, archive: XCTUnwrap(URL(string: value))), value)
            }
        }
    }
}
