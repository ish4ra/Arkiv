import Foundation
import XCTest
import ArkivFinderIntegration
@testable import ArkivCore
#if os(Linux)
import Glibc
#endif

/// Every Finder action on real archives of every supported format, through the
/// same `FinderRequest` and `FinderExtractor` that Finder Sync and Services use.
final class FinderFormatExtractionTests: XCTestCase {
    private struct Case {
        /// The selected file, and what it (and its sibling volumes) are copied from.
        let name: String
        let files: [String: String]
        let folder: String
        var password: String? = nil
        var state: ArchiveIntegrityState = .ok
    }
    private var fixtures: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tests/fixtures") }
    private let manager = FileManager.default

    override func setUp() {
        super.setUp()
        #if os(Linux)
        setlocale(LC_CTYPE, "C.UTF-8")
        #endif
    }

    private func single(_ name: String, _ fixture: String, _ folder: String, password: String? = nil,
                        state: ArchiveIntegrityState = .ok) -> Case {
        Case(name: name, files: [name: fixture], folder: folder, password: password, state: state)
    }
    /// A whole volume set, with `selected` as the file right-clicked in Finder.
    private func volumes(_ directory: String, _ set: String, selected: String, password: String? = nil) throws -> Case {
        let names = try manager.contentsOfDirectory(atPath: fixtures.appendingPathComponent(directory).path)
            .filter { $0.hasPrefix(set + ".part") || $0.hasPrefix(set + ".7z.") }
        XCTAssertTrue(names.contains(selected))
        return Case(name: selected, files: Dictionary(uniqueKeysWithValues: names.map { ($0, directory + "/" + $0) }), folder: set, password: password)
    }
    private func cases() throws -> [Case] {
        var all = [
            single("Movie.rar", "rar/rar4-stored.rar", "Movie"), single("MOVIE.RAR", "rar/rar4-best.rar", "MOVIE"),
            single("Five.rar", "rar/rar5-compressed.rar", "Five"), single("Multi.rar", "rar/rar5-multiple.rar", "Multi"),
            single("Plain.7z", "basic.7z", "Plain"),
            single("Tape.tar", try plainTAR().path, "Tape", state: .warning),
            single("Locked.zip", "zip-aes/pyzipper-ae2-256-8.zip", "Locked", password: "fixture password"),
            try volumes("rar-multipart", "rar4-stored-single", selected: "rar4-stored-single.part1.rar"),
            try volumes("rar-multipart", "rar4-stored-single", selected: "rar4-stored-single.part3.rar"),
            try volumes("rar-multipart", "rar5-compressed", selected: "rar5-compressed.part01.rar"),
            try volumes("rar-multipart", "rar5-compressed", selected: "rar5-compressed.part08.rar"),
            try volumes("split-sevenzip", "store", selected: "store.7z.001"),
            try volumes("split-sevenzip", "lzma2", selected: "lzma2.7z.001"),
            try volumes("split-sevenzip", "lzma2", selected: "lzma2.7z.002"),
            try volumes("split-sevenzip", "encrypted", selected: "encrypted.7z.001", password: "fixture password"),
            try volumes("split-sevenzip", "data-encrypted", selected: "data-encrypted.7z.002", password: "fixture password"),
        ]
        for (codec, suffixes) in [("gz", ["tar.gz", "TAR.GZ", "tgz"]), ("bz2", ["tar.bz2", "tbz2", "tbz"]),
                                  ("xz", ["tar.xz", "txz"]), ("zst", ["tar.zst", "tzst"])] {
            // TAR has no payload checksum, so a complete test still reports a warning.
            for suffix in suffixes { all.append(single("Source 1.2." + suffix, "compressed.tar." + codec, "Source 1.2", state: .warning)) }
            all.append(single("データ.sql." + codec, "standalone.sql." + codec, "データ.sql"))
        }
        return all
    }

    private func plainTAR() throws -> URL {
        let root = try temporary(); addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("notes é", isDirectory: true)
        try manager.createDirectory(at: source, withIntermediateDirectories: false)
        try Data("plain tar".utf8).write(to: source.appendingPathComponent("note.txt"))
        return try ArchiveCreator().create(.init(sources: [source], destination: root, name: "plain", format: .tar), cancellation: .init(), progress: { _ in })
    }
    private func temporary() throws -> URL {
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }
    /// A folder holding only the case's files, plus their original bytes.
    private func prepare(_ item: Case) throws -> (root: URL, archive: URL, originals: [String: Data]) {
        let root = try temporary()
        var originals: [String: Data] = [:]
        for (name, fixture) in item.files {
            originals[name] = try Data(contentsOf: fixture.hasPrefix("/") ? URL(fileURLWithPath: fixture) : fixtures.appendingPathComponent(fixture))
            try originals[name]!.write(to: root.appendingPathComponent(name))
        }
        return (root, root.appendingPathComponent(item.name), originals)
    }
    private func contents(_ url: URL) throws -> Set<String> { Set(try manager.contentsOfDirectory(atPath: url.path)) }
    private func run(_ action: FinderAction, _ archive: URL, to destination: URL? = nil, password: String?,
                     progress: @escaping @Sendable (ArchiveProgress) -> Void = { _ in }) throws -> ArchiveExtractionReport {
        try FinderExtractor().extractReporting(FinderRequest(action: action, urls: [archive]), destination: destination,
                                               password: password, cancellation: .init(), progress: progress)
    }
    /// Every listed file exists with its exact size, and its stored CRC32 when the format has one.
    private func verify(_ entries: [ArchiveEntry], in output: URL, _ name: String) throws {
        let files = entries.filter { $0.kind == .file }
        XCTAssertFalse(files.isEmpty, name)
        for entry in files {
            let data = try Data(contentsOf: output.appendingPathComponent(entry.path))
            XCTAssertEqual(Int64(data.count), entry.size, "\(name): \(entry.path)")
            if let crc = entry.metadata.crc32 { XCTAssertEqual(RARMultipartTests.crc32(data), crc, "\(name): \(entry.path)") }
        }
        for entry in entries where entry.kind == .directory {
            var directory: ObjCBool = false
            XCTAssertTrue(manager.fileExists(atPath: output.appendingPathComponent(entry.path).path, isDirectory: &directory) && directory.boolValue, "\(name): \(entry.path)")
        }
    }

    func testEveryActionOnEveryFormat() throws {
        let engine = LibArchiveEngine()
        var suffixes = Set<String>()
        for item in try cases() {
            let (root, archive, originals) = try prepare(item)
            defer { try? manager.removeItem(at: root) }
            suffixes.insert(archive.pathExtension.lowercased())
            let sources = Set(item.files.keys)
            // Open in Arkiv: the request validates and the browser's engine lists it.
            let open = try FinderRequest(action: .open, urls: [archive])
            let entries = try engine.inspect(open.archive, cancellation: .init(), password: item.password).entries
            XCTAssertEqual(open.folderName, item.folder, item.name)
            // Test Archive writes nothing.
            XCTAssertEqual(try engine.test(FinderRequest(action: .test, urls: [archive]).archive, cancellation: .init(), password: item.password).state, item.state, item.name)
            XCTAssertEqual(try contents(root), sources, item.name)

            // Extract to "<name>/", twice.
            let first = try run(.extractFolder, archive, password: item.password)
            XCTAssertEqual(first.url.lastPathComponent, item.folder, item.name)
            XCTAssertEqual(first.warnings.map(\.path), [], item.name)
            try verify(entries, in: first.url, item.name)
            let second = try run(.extractFolder, archive, password: item.password)
            XCTAssertEqual(second.url.lastPathComponent, item.folder + " (2)", item.name)
            try verify(entries, in: second.url, item.name)
            XCTAssertEqual(try contents(root), sources.union([item.folder, item.folder + " (2)"]), item.name)

            // Extract To…: only the chosen folder changes.
            let chosen = try temporary(); defer { try? manager.removeItem(at: chosen) }
            let elsewhere = try run(.extractTo, archive, to: chosen, password: item.password)
            XCTAssertEqual(elsewhere.url.lastPathComponent, item.folder, item.name)
            XCTAssertEqual(try contents(chosen), [item.folder], item.name)
            try verify(entries, in: elsewhere.url, item.name)

            // Extract Here: the archive's own top-level items, no wrapper.
            let (here, hereArchive, _) = try prepare(item); defer { try? manager.removeItem(at: here) }
            let top = try contents(first.url)
            XCTAssertEqual(try run(.extractHere, hereArchive, password: item.password).url.lastPathComponent, here.lastPathComponent, item.name)
            XCTAssertEqual(try contents(here), sources.union(top), item.name)
            try verify(entries, in: here, item.name)

            for (name, data) in originals {
                XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name)), data, "Source changed: \(name)")
                XCTAssertEqual(try Data(contentsOf: here.appendingPathComponent(name)), data, "Source changed: \(name)")
            }
        }
        // A new suffix in the shared list needs a real archive here.
        XCTAssertEqual(Set(FinderArchiveName.singleSuffixes).subtracting(suffixes), [], "No real archive tests these suffixes")
    }

    func testKnownContentOfCompressedTARAndStandaloneStreams() throws {
        let text = Data(String(repeating: "database content é 🐘\n", count: 10000).utf8)
        for codec in ["gz", "bz2", "xz", "zst"] {
            let tar = try prepare(single("s.tar." + codec, "compressed.tar." + codec, "s")); defer { try? manager.removeItem(at: tar.root) }
            let folder = try run(.extractFolder, tar.archive, password: nil).url
            XCTAssertEqual(try contents(folder), ["folder", "empty", "nested.zip", "empty-folder", "symbolic", "hard"], codec)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("folder/é 🐘.txt")), Data("hello".utf8), codec)
            let stream = try prepare(single("dump.sql." + codec, "standalone.sql." + codec, "dump.sql")); defer { try? manager.removeItem(at: stream.root) }
            _ = try run(.extractHere, stream.archive, password: nil)
            XCTAssertEqual(try contents(stream.root), ["dump.sql", "dump.sql." + codec])
            XCTAssertEqual(try Data(contentsOf: stream.root.appendingPathComponent("dump.sql")), text, codec)
        }
    }

    func testUnsafeEntriesAreSkippedAndReported() throws {
        let item = single("Links.tar", "links-and-special.tar", "Links")
        let (root, archive, _) = try prepare(item); defer { try? manager.removeItem(at: root) }
        let report = try run(.extractFolder, archive, password: nil)
        XCTAssertEqual(report.warnings.map(\.path), ["unsupported-pipe"])
        XCTAssertFalse(manager.fileExists(atPath: report.url.appendingPathComponent("unsupported-pipe").path))
    }

    func testExistingItemsAreNeverReplaced() throws {
        for item in try cases() {
            let (root, archive, _) = try prepare(item); defer { try? manager.removeItem(at: root) }
            let probe = try temporary(); defer { try? manager.removeItem(at: probe) }
            let top = try contents(run(.extractTo, archive, to: probe, password: item.password).url).sorted()
            let occupied = root.appendingPathComponent(try XCTUnwrap(top.first))
            try Data("keep".utf8).write(to: occupied)
            XCTAssertThrowsError(try run(.extractHere, archive, password: item.password), item.name) { error in
                guard let failure = error as? FinderExtractionFailure else { return XCTFail("\(item.name): \(error)") }
                XCTAssertEqual(failure.publishedCount, 0, item.name)
                XCTAssertEqual(try? contents(failure.recoveryURL).sorted(), top, item.name)
                try? manager.removeItem(at: failure.recoveryURL)
            }
            XCTAssertEqual(try Data(contentsOf: occupied), Data("keep".utf8), item.name)
            XCTAssertEqual(try contents(root), Set(item.files.keys).union([top[0]]), item.name)
            // A file already using the folder name moves the output to "(2)".
            let folder = root.appendingPathComponent(item.folder)
            if !manager.fileExists(atPath: folder.path) { try Data("keep".utf8).write(to: folder) }
            XCTAssertEqual(try run(.extractFolder, archive, password: item.password).url.lastPathComponent, item.folder + " (2)", item.name)
            XCTAssertEqual(try Data(contentsOf: folder), Data("keep".utf8), item.name)
        }
    }

    func testMissingAndWrongPasswordsWriteNothing() throws {
        let locked = try cases().filter { $0.password != nil }
        XCTAssertEqual(locked.count, 3)
        for item in locked {
            let (root, archive, _) = try prepare(item); defer { try? manager.removeItem(at: root) }
            for action in [FinderAction.extractHere, .extractFolder, .extractTo] {
                XCTAssertThrowsError(try run(action, archive, to: root, password: nil), item.name) {
                    guard case ArchiveFailure.passwordRequired = $0 else { return XCTFail("\(item.name): \($0)") }
                }
                XCTAssertThrowsError(try run(action, archive, to: root, password: "wrong"), item.name) {
                    guard case ArchiveFailure.wrongPassword = $0 else { return XCTFail("\(item.name): \($0)") }
                }
                XCTAssertEqual(try contents(root), Set(item.files.keys), item.name)
            }
        }
    }

    func testCreatedEncryptedSevenZipAndMissingVolume() throws {
        let root = try temporary(); defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("note.txt"); try Data("secret note".utf8).write(to: source)
        let archive = try ArchiveCreator().create(.init(sources: [source], destination: root, name: "Private", format: .sevenZip, password: "pass", encryptFilenames: true),
                                                  cancellation: .init(), progress: { _ in })
        let output = try run(.extractFolder, archive, password: "pass").url
        XCTAssertEqual(output.lastPathComponent, "Private")
        XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("note.txt")), Data("secret note".utf8))

        for item in [try volumes("rar-multipart", "rar5-compressed", selected: "rar5-compressed.part01.rar"),
                     try volumes("split-sevenzip", "lzma2", selected: "lzma2.7z.001")] {
            let (folder, first, _) = try prepare(item); defer { try? manager.removeItem(at: folder) }
            let second = try XCTUnwrap(item.files.keys.sorted().dropFirst().first)
            try manager.removeItem(at: folder.appendingPathComponent(second))
            let before = try contents(folder)
            XCTAssertThrowsError(try run(.extractHere, first, password: nil), item.name)
            XCTAssertEqual(try LibArchiveEngine().test(first, cancellation: .init()).state, .missingVolume, item.name)
            XCTAssertEqual(try contents(folder), before, item.name)
        }
    }

    func testCancellationLeavesOnlyTheSources() throws {
        for item in try cases() where item.password == nil {
            let (root, archive, _) = try prepare(item); defer { try? manager.removeItem(at: root) }
            let token = ArchiveCancellation(); token.cancel()
            for action in [FinderAction.extractHere, .extractFolder] {
                XCTAssertThrowsError(try FinderExtractor().extract(FinderRequest(action: action, urls: [archive]), cancellation: token, progress: { _ in }), item.name) {
                    guard case ArchiveFailure.cancelled = $0 else { return XCTFail("\(item.name): \($0)") }
                }
            }
            XCTAssertEqual(try contents(root), Set(item.files.keys), item.name)
        }
    }

    /// The menu's name rule must accept every name the engine treats as a volume.
    func testRequestAndEngineAgreeOnNames() throws {
        let root = try temporary(); defer { try? manager.removeItem(at: root) }
        let names = ["a.zip", "a.tar", "a.7z", "a.rar", "a.part1.rar", "a.part01.rar", "a.part0001.rar", "a.tar.gz", "a.tgz", "a.tar.bz2", "a.tbz2", "a.tbz",
                     "a.tar.xz", "a.txz", "a.tar.zst", "a.tzst", "a.gz", "a.bz2", "a.xz", "a.zst", "a.7z.001", "a.7z.002"]
        for name in names.flatMap({ [$0, $0.uppercased(), $0.capitalized] }) {
            let url = root.appendingPathComponent(name); try Data().write(to: url)
            let request = try FinderRequest(action: .extractFolder, urls: [url])
            XCTAssertEqual(request.folderName.lowercased(), "a", name)
            if MultipartRAR.matches(url) { XCTAssertFalse(request.folderName.lowercased().contains("part"), name) }
            XCTAssertEqual(SplitSevenZip.matches(url), name.lowercased().contains(".7z."), name)
            try manager.removeItem(at: url)
        }
        for name in ["a.txt", "a.r00", "a.z01", "a.zip.001", "a.001", ".zip", "a"] {
            let url = root.appendingPathComponent(name); try Data().write(to: url)
            XCTAssertThrowsError(try FinderRequest(action: .open, urls: [url]), name)
        }
        for name in ["d.rar", "d.tar.gz", "d.7z.001"] {
            let directory = root.appendingPathComponent(name), link = root.appendingPathComponent("l" + name)
            try manager.createDirectory(at: directory, withIntermediateDirectories: false)
            try manager.createSymbolicLink(at: link, withDestinationURL: fixtures.appendingPathComponent("rar/rar4-stored.rar"))
            XCTAssertThrowsError(try FinderRequest(action: .open, urls: [directory]), name)
            XCTAssertThrowsError(try FinderRequest(action: .open, urls: [link]), name)
        }
        for value in ["https://example.com/a.rar", "file://remote/a.rar", "file:///tmp/a.rar?x", "file:///tmp/a%00.rar"] {
            XCTAssertThrowsError(try FinderRequest(action: .open, urls: [XCTUnwrap(URL(string: value))]), value)
        }
    }
}
