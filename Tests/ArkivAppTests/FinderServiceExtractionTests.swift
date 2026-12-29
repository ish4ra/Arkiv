import AppKit
import XCTest
@testable import ArkivApp
import ArkivCore
import ArkivFinderIntegration

/// Whole Finder operations in the app: the URL Finder Sync sends (or a Services
/// pasteboard) through `FinderServiceProvider` to files on disk, using real archives.
@MainActor
final class FinderServiceExtractionTests: XCTestCase {
    private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tests/fixtures")
    private let manager = FileManager.default

    private final class Log {
        var alerts: [String] = [], prompts: [Bool] = [], warnings: [String] = [], revealed: [URL] = [], opened: [URL] = []
        var passwords: [String?] = []
        var destination: URL?
        var choosers = 0
    }
    private func makeProvider(_ log: Log) -> FinderServiceProvider {
        _ = NSApplication.shared
        return FinderServiceProvider(interaction: FinderInteraction(
            alert: { log.alerts.append($0.messageText + "|" + $0.informativeText); return .alertFirstButtonReturn },
            password: { _, retry, done in log.prompts.append(retry); done(log.passwords.isEmpty ? nil : log.passwords.removeFirst()) },
            destination: { _ in log.choosers += 1; return log.destination },
            warnings: { log.warnings += $0.warnings.map(\.path) },
            reveal: { log.revealed += $0 }), openArchive: { log.opened.append($0) })
    }
    private func folder(_ files: [String: String]) throws -> URL {
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        for (name, fixture) in files { try manager.copyItem(at: fixtures.appendingPathComponent(fixture), to: root.appendingPathComponent(name)) }
        return root
    }
    private func names(_ url: URL) throws -> Set<String> { Set(try manager.contentsOfDirectory(atPath: url.path)) }
    private func run(_ provider: FinderServiceProvider, _ command: FinderCommand, _ archive: URL) async throws {
        let idle = expectation(description: "\(command) \(archive.lastPathComponent)")
        provider.onIdle = { idle.fulfill() }
        try provider.receive(FinderHandoff(command: command, archive: archive).url)
        await fulfillment(of: [idle], timeout: 60)
        // A cancelled password prompt reports idle through the same path.
        XCTAssertFalse(provider.isBusy, archive.lastPathComponent)
        provider.onIdle = nil
    }

    private struct Sample { let name: String; let files: [String: String]; let folder: String; let expect: Set<String> }
    private func volumes(_ directory: String, _ prefix: String) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try names(fixtures.appendingPathComponent(directory)).filter { $0.hasPrefix(prefix) }.map { ($0, directory + "/" + $0) })
    }
    private func samples() throws -> [Sample] {
        let tar: Set<String> = ["folder", "empty", "nested.zip", "empty-folder", "symbolic", "hard"]
        var all = [
            Sample(name: "Movie.rar", files: ["Movie.rar": "rar/rar4-stored.rar"], folder: "Movie",
                   expect: ["test.txt", "testlink", "testdir", "testemptydir"]),
            Sample(name: "rar4-stored-single.part2.rar", files: try volumes("rar-multipart", "rar4-stored-single.part"), folder: "rar4-stored-single", expect: []),
            Sample(name: "rar5-compressed.part01.rar", files: try volumes("rar-multipart", "rar5-compressed.part"), folder: "rar5-compressed", expect: []),
            Sample(name: "lzma2.7z.001", files: try volumes("split-sevenzip", "lzma2.7z."), folder: "lzma2", expect: ["tree"]),
            Sample(name: "Plain.7z", files: ["Plain.7z": "basic.7z"], folder: "Plain", expect: []),
        ]
        let compressed: [(suffix: String, codec: String)] = [("tar.gz", "gz"), ("tar.bz2", "bz2"), ("tar.xz", "xz"), ("tar.zst", "zst"),
                                                             ("tgz", "gz"), ("tbz2", "bz2"), ("txz", "xz"), ("tzst", "zst")]
        for (suffix, codec) in compressed {
            let name = "Source." + suffix
            all.append(Sample(name: name, files: [name: "compressed.tar." + codec], folder: "Source", expect: tar))
        }
        for codec in ["gz", "bz2", "xz", "zst"] {
            let name = "dump.sql." + codec
            all.append(Sample(name: name, files: [name: "standalone.sql." + codec], folder: "dump.sql", expect: ["dump.sql"]))
        }
        return all
    }

    func testEveryFinderCommandRunsOnRealArchives() async throws {
        for sample in try samples() {
            let log = Log(), provider = makeProvider(log)
            let root = try folder(sample.files), sources = Set(sample.files.keys)
            let archive = root.appendingPathComponent(sample.name)

            try provider.receive(FinderHandoff(command: .open, archive: archive).url)
            XCTAssertEqual(log.opened.map(\.lastPathComponent), [sample.name])
            try await run(provider, .test, archive)
            XCTAssertEqual(log.alerts.count, 1, sample.name)
            XCTAssertTrue(["Test Archive — OK", "Test Archive — Warning"].contains { log.alerts.first?.hasPrefix($0) == true }, "\(sample.name): \(log.alerts)")
            XCTAssertEqual(try names(root), sources, "Testing writes nothing: \(sample.name)")

            try await run(provider, .extractFolder, archive)
            let top = try names(root.appendingPathComponent(sample.folder))
            XCTAssertFalse(top.isEmpty, sample.name)
            if !sample.expect.isEmpty { XCTAssertEqual(top, sample.expect, sample.name) }
            XCTAssertEqual(try names(root), sources.union([sample.folder]), sample.name)

            let chosen = try folder([:])
            log.destination = chosen
            try await run(provider, .extractTo, archive)
            XCTAssertEqual(log.choosers, 1)
            XCTAssertEqual(try names(chosen), [sample.folder], sample.name)
            XCTAssertEqual(log.revealed.map(\.lastPathComponent), [sample.folder], "Only Extract To reveals its output")

            let here = try folder(sample.files)
            try await run(provider, .extractHere, here.appendingPathComponent(sample.name))
            XCTAssertEqual(try names(here), sources.union(top), sample.name)
            XCTAssertEqual(log.alerts.count, 1, "\(sample.name): \(log.alerts)")
            XCTAssertEqual(log.prompts, [], sample.name)
            XCTAssertEqual(log.warnings, [], sample.name)
        }
    }

    func testWrongThenRightPasswordExtractsEncryptedArchives() async throws {
        for (name, files, output) in [
            ("Locked.zip", ["Locked.zip": "zip-aes/pyzipper-ae2-256-8.zip"], "Locked"),
            ("encrypted.7z.001", try volumes("split-sevenzip", "encrypted.7z."), "encrypted"),
        ] {
            let log = Log(), provider = makeProvider(log)
            let root = try folder(files), archive = root.appendingPathComponent(name)
            log.passwords = ["wrong", "fixture password"]
            try await run(provider, .extractFolder, archive)
            XCTAssertEqual(log.prompts, [false, true], name)
            XCTAssertFalse(try names(root.appendingPathComponent(output)).isEmpty, name)
            XCTAssertEqual(log.alerts, [], name)

            // "Extract to…" asks for the folder once, not again for each password.
            log.prompts = []; log.passwords = ["wrong", "fixture password"]; log.destination = try folder([:])
            try await run(provider, .extractTo, archive)
            XCTAssertEqual(log.prompts, [false, true], name)
            XCTAssertEqual(log.choosers, 1, name)
            XCTAssertEqual(try names(XCTUnwrap(log.destination)), [output], name)

            log.prompts = []; log.passwords = ["fixture password"]
            try await run(provider, .test, archive)
            XCTAssertEqual(log.prompts, [false], name)
            XCTAssertTrue(log.alerts.last?.hasPrefix("Test Archive — OK") == true, "\(log.alerts)")

            // Cancelling the prompt ends the operation and writes nothing.
            let before = try names(root)
            log.prompts = []; log.passwords = [nil]
            try await run(provider, .extractHere, archive)
            XCTAssertEqual(log.prompts, [false], name)
            XCTAssertEqual(try names(root), before, name)
        }
    }

    func testCancelledChooserConflictsAndDamageLeaveFilesAlone() async throws {
        let log = Log(), provider = makeProvider(log)
        let root = try folder(["Movie.rar": "rar/rar4-stored.rar", "photo.jpg.gz": "standalone.sql.gz"])
        try await run(provider, .extractTo, root.appendingPathComponent("Movie.rar"))
        XCTAssertEqual(try names(root), ["Movie.rar", "photo.jpg.gz"], "A cancelled chooser extracts nothing")
        XCTAssertEqual(log.alerts, [])

        let photo = root.appendingPathComponent("photo.jpg")
        try Data("mine".utf8).write(to: photo)
        try await run(provider, .extractHere, root.appendingPathComponent("photo.jpg.gz"))
        XCTAssertEqual(try Data(contentsOf: photo), Data("mine".utf8))
        XCTAssertTrue(log.alerts.last?.hasPrefix("Finder extraction stopped") == true, "\(log.alerts)")

        for name in ["Broken.rar", "Broken.tar.gz", "Broken.7z.001"] {
            let damaged = try folder([:])
            try Data("not an archive".utf8).write(to: damaged.appendingPathComponent(name))
            let count = log.alerts.count
            try await run(provider, .extractHere, damaged.appendingPathComponent(name))
            XCTAssertEqual(log.alerts.count, count + 1, "\(name) reports its failure")
            XCTAssertEqual(try names(damaged), [name])
        }
    }

    func testServicesPasteboardAcceptsEveryFormat() async throws {
        let log = Log(), provider = makeProvider(log)
        let root = try folder([:])
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        for name in ["a.zip", "a.tar", "a.7z", "a.rar", "a.gz", "a.bz2", "a.xz", "a.zst", "a.tgz", "a.tbz2", "a.tbz", "a.txz", "a.tzst",
                     "a.tar.gz", "a.TAR.BZ2", "a.tar.xz", "a.tar.zst", "a.part1.rar", "a.7z.001"] {
            let archive = root.appendingPathComponent(name)
            try Data().write(to: archive)
            pasteboard.clearContents()
            XCTAssertTrue(pasteboard.writeObjects([archive as NSURL]))
            let request = try FinderServiceProvider.request(from: pasteboard, userData: "extractFolder")
            XCTAssertEqual(request.archive.lastPathComponent, name)
            XCTAssertEqual(request.folderName, "a", name)
            try manager.removeItem(at: archive)
        }
        // One real operation through the Services entry point itself.
        let real = try folder(["Movie.rar": "rar/rar4-stored.rar"])
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([real.appendingPathComponent("Movie.rar") as NSURL]))
        let idle = expectation(description: "service")
        provider.onIdle = { idle.fulfill() }
        var error: NSString?
        provider.performFinderAction(pasteboard, userData: "extractFolder", error: &error)
        XCTAssertNil(error)
        await fulfillment(of: [idle], timeout: 60)
        XCTAssertEqual(try names(real), ["Movie.rar", "Movie"])
    }
}
