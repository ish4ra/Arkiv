import Foundation
import XCTest
#if os(Linux)
import Glibc
#endif
@testable import ArkivCore

/// Read-only multipart RAR through Apple's system libarchive, on the independent
/// libarchive v3.7.4 corpus volumes in tests/fixtures/rar-multipart.
final class RARMultipartTests: XCTestCase {
    private var fixtures: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tests/fixtures/rar-multipart") }
    private let sets: [String: (count: Int, width: Int)] = ["rar4-stored-single": (3, 1), "rar4-stored-multiple": (6, 1), "rar4-stored-tree": (10, 2),
                                                            "rar5-compressed": (8, 2), "rar4-compressed": (4, 4), "rar5-solid": (4, 2)]
    private let htmlCRC: UInt32 = 0x5e05a663

    override func setUp() {
        super.setUp()
        #if os(Linux)
        setlocale(LC_CTYPE, "C.UTF-8")
        #endif
    }
    private func name(_ set: String, _ number: Int) -> String {
        let width = sets[set]!.width
        return set + ".part" + String(repeating: "0", count: max(0, width - String(number).count)) + String(number) + ".rar"
    }
    private func copy(_ set: String, into root: URL) throws {
        for number in 1...sets[set]!.count {
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent(name(set, number)), to: root.appendingPathComponent(name(set, number)))
        }
    }
    private func temporary() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    static func crc32(_ data: Data) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 { var c = UInt32(i); for _ in 0..<8 { c = c & 1 != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1 }; table[i] = c }
        var crc: UInt32 = 0xffffffff
        for byte in data { crc = table[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8) }
        return crc ^ 0xffffffff
    }

    func testNameRuleAndLaterVolumeTyping() {
        for (file, expected) in [("a.part1.rar", true), ("A.PART0001.RAR", true), ("a.b.part12.Rar", true), ("a.rar", false), ("a.r00", false),
                                 ("a.part.rar", false), ("a.part12345.rar", false), ("part1.rar", false), ("a.7z.001", false)] {
            XCTAssertEqual(MultipartRAR.matches(URL(fileURLWithPath: "/tmp/" + file)), expected, file)
        }
        XCTAssertTrue(MultipartRAR.isVolume(fixtures.appendingPathComponent(name("rar4-stored-single", 2))))
        XCTAssertTrue(MultipartRAR.isVolume(fixtures.appendingPathComponent(name("rar5-compressed", 1))))
        XCTAssertFalse(MultipartRAR.isVolume(fixtures.deletingLastPathComponent().appendingPathComponent("rar/rar4-volume.rar")), "not a .partN.rar name")
    }

    func testCompleteSetsFromFirstAndLaterVolumesAllWorkflows() throws {
        let engine = LibArchiveEngine()
        for set in ["rar4-stored-single", "rar4-stored-multiple", "rar4-stored-tree", "rar5-compressed"] {
            let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
            try copy(set, into: root)
            for number in [1, sets[set]!.count] {
                let url = root.appendingPathComponent(name(set, number))
                let current = try engine.inspect(url, cancellation: .init())
                let metadata = try XCTUnwrap(current.metadata)
                XCTAssertEqual(metadata.multipart, true)
                XCTAssertEqual(metadata.format, (set.hasPrefix("rar5") ? "RAR5" : "RAR") + " (multipart, \(sets[set]!.count) volumes)")
                XCTAssertEqual(metadata.solid, false); XCTAssertEqual(metadata.dataEncrypted, false)
                XCTAssertEqual(metadata.physicalSize, try (1...sets[set]!.count).reduce(UInt64(0)) { total, n in
                    total + UInt64(try FileManager.default.attributesOfItem(atPath: fixtures.appendingPathComponent(name(set, n)).path)[.size] as! NSNumber)
                })
                XCTAssertTrue(current.isMultipart)
                XCTAssertFalse(ArchiveAdditionUpdater().capability(for: current).isAvailable)
                XCTAssertFalse(ArchiveZIPUpdater().canAdd(to: current))
                XCTAssertEqual(try engine.test(url, cancellation: .init()).state, .ok)
                let file = try XCTUnwrap(current.entries.first { $0.kind == .file && $0.size > 0 })
                XCTAssertNotNil(file.metadata.packedSize); XCTAssertNotNil(file.metadata.crc32); XCTAssertNotNil(file.metadata.modificationTime)
                XCTAssertEqual(file.metadata.compressionMethod, set.hasPrefix("rar5") ? "RAR5 m5" : "RAR4 m0")
                let all = try engine.extract(current, ids: nil, into: root, cancellation: .init(), progress: { _ in })
                for entry in current.entries where entry.kind == .file {
                    let data = try Data(contentsOf: all.appendingPathComponent(entry.path))
                    XCTAssertEqual(Int64(data.count), entry.size, entry.path)
                    XCTAssertEqual(Self.crc32(data), entry.metadata.crc32, entry.path)
                    if !set.hasPrefix("rar5") { XCTAssertEqual(Self.crc32(data), htmlCRC, entry.path) }
                }
                let selected = try engine.extract(current, ids: [file.id], into: root, cancellation: .init(), progress: { _ in })
                let expected = try Data(contentsOf: all.appendingPathComponent(file.path))
                XCTAssertEqual(try Data(contentsOf: selected.appendingPathComponent(file.path)), expected)
                let session = ArchiveOpenSession()
                let opened = try session.prepare(current, path: file.path, cancellation: .init())
                try session.validateForLaunch(opened, cancellation: .init())
                XCTAssertEqual(try Data(contentsOf: opened.url), expected)
                let drag = try ArchiveDragSession(snapshot: current, paths: [file.path])
                let target = root.appendingPathComponent(UUID().uuidString)
                _ = try drag.write(item: drag.items[0], to: target)
                XCTAssertEqual(try Data(contentsOf: target), expected)
                session.close()
            }
        }
    }

    func testPrivateSpoolLivesOnlyAsLongAsTheSnapshot() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try copy("rar5-compressed", into: root)
        var spool: URL?
        do {
            let snapshot = try LibArchiveEngine().inspect(root.appendingPathComponent(name("rar5-compressed", 3)), cancellation: .init())
            spool = snapshot.multipartRAR?.spool.directory
            XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(spool).path))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(spool).path))
        for number in 1...8 {
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name("rar5-compressed", number))),
                           try Data(contentsOf: fixtures.appendingPathComponent(name("rar5-compressed", number))), "volumes are never modified")
        }
    }

    func testTreeLinksAndEmptyFolders() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try copy("rar4-stored-tree", into: root)
        let snapshot = try LibArchiveEngine().inspect(root.appendingPathComponent(name("rar4-stored-tree", 4)), cancellation: .init())
        XCTAssertEqual(snapshot.entries.filter { $0.kind == .symbolicLink }.count, 6)
        XCTAssertTrue(snapshot.entries.contains { $0.kind == .directory && $0.path.hasPrefix("testemptydir") })
        let out = try LibArchiveEngine().extract(snapshot, ids: nil, into: root, cancellation: .init(), progress: { _ in })
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: out.appendingPathComponent("testsymlink").path), "testdir/LibarchiveAddingTest.html")
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("testdir/testemptysubdir").path))
    }

    func testCompressedRAR4SetDecodesOnThisMac() throws {
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try copy("rar4-compressed", into: root)
        let url = root.appendingPathComponent(name("rar4-compressed", 2))
        let result = try LibArchiveEngine().test(url, cancellation: .init())
        print("rar4-compressed multipart with \(LibArchiveEngine.version): \(result.state.rawValue) \(result.detail)")
        #if os(macOS)
        XCTAssertEqual(result.state, .ok, result.detail)
        let snapshot = try LibArchiveEngine().inspect(url, cancellation: .init())
        XCTAssertEqual(snapshot.entries.filter { $0.kind != .directory }.map(\.path),
                       ["ppmd_lzss_conversion_test.txt", "LibarchiveAddingTest.html", "testlink", "testdir/test.txt", "testdir/LibarchiveAddingTest.html"])
        XCTAssertEqual(snapshot.entries.filter { $0.kind == .directory }.count, 2)
        let text = try XCTUnwrap(snapshot.entries.first { $0.path == "testdir/test.txt" })
        let out = try LibArchiveEngine().extract(snapshot, ids: [text.id], into: root, cancellation: .init(), progress: { _ in })
        XCTAssertEqual(try Data(contentsOf: out.appendingPathComponent(text.path)), Data("test text document\r\n".utf8))
        XCTAssertEqual(snapshot.entries.first?.size, 241_647_978)
        XCTAssertEqual(snapshot.entries.first?.metadata.crc32, 0xf72b4477)
        #endif
    }

    func testMissingFirstMiddleAndFinalVolumes() throws {
        let engine = LibArchiveEngine()
        for (missing, opened, expected) in [(1, 4, "Missing first volume: rar4-stored-tree.part01.rar"),
                                            (5, 2, "Missing volume: rar4-stored-tree.part05.rar"),
                                            (10, 3, "Missing volume: rar4-stored-tree.part10.rar (the set continues after rar4-stored-tree.part09.rar)")] {
            let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
            try copy("rar4-stored-tree", into: root)
            try FileManager.default.removeItem(at: root.appendingPathComponent(name("rar4-stored-tree", missing)))
            let url = root.appendingPathComponent(name("rar4-stored-tree", opened))
            let result = try engine.test(url, cancellation: .init())
            XCTAssertEqual(result.state, .missingVolume); XCTAssertEqual(result.detail, expected)
            XCTAssertThrowsError(try engine.inspect(url, cancellation: .init())) { XCTAssertEqual($0.localizedDescription, expected) }
        }
    }

    func testCorruptUnsupportedChangedAndCancelled() throws {
        let engine = LibArchiveEngine()
        let root = try temporary(); defer { try? FileManager.default.removeItem(at: root) }
        try copy("rar4-stored-single", into: root)
        let first = root.appendingPathComponent(name("rar4-stored-single", 1)), middle = root.appendingPathComponent(name("rar4-stored-single", 2))
        let original = try Data(contentsOf: middle)
        var flipped = original; flipped[3000] ^= 1
        try flipped.write(to: middle)
        XCTAssertEqual(try engine.test(first, cancellation: .init()).state, .crcError)
        XCTAssertThrowsError(try engine.inspect(first, cancellation: .init()))
        try original.prefix(original.count - 9).write(to: middle)
        XCTAssertEqual(try engine.test(first, cancellation: .init()).state, .corrupt)
        try original.write(to: middle)

        let snapshot = try engine.inspect(first, cancellation: .init())
        let entry = try XCTUnwrap(snapshot.entries.first)
        let session = ArchiveOpenSession(); defer { session.close() }
        let opened = try session.prepare(snapshot, path: entry.path, cancellation: .init())
        let drag = try ArchiveDragSession(snapshot: snapshot, paths: [entry.path])
        let replacement = root.appendingPathComponent("replacement")
        try original.write(to: replacement)
        _ = try FileManager.default.replaceItemAt(middle, withItemAt: replacement)
        let output = root.appendingPathComponent("output"); try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        XCTAssertThrowsError(try engine.extract(snapshot, ids: nil, into: output, cancellation: .init(), progress: { _ in }))
        XCTAssertThrowsError(try session.validateForLaunch(opened, cancellation: .init()))
        XCTAssertThrowsError(try drag.write(item: drag.items[0], to: output.appendingPathComponent("drag")))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), [])

        let cancelled = ArchiveCancellation(); cancelled.cancel()
        XCTAssertThrowsError(try engine.inspect(first, cancellation: cancelled)) { guard case ArchiveFailure.cancelled = $0 else { return XCTFail("\($0)") } }

        try copy("rar5-solid", into: root)
        let solid = root.appendingPathComponent(name("rar5-solid", 3))
        XCTAssertEqual(try engine.test(solid, cancellation: .init()).state, .unsupportedMethod)
        XCTAssertThrowsError(try engine.inspect(solid, cancellation: .init()))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".arkiv-") || $0.hasPrefix("Arkiv Extracted") }, [])
    }
}
