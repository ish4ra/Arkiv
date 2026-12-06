import Foundation
import CArkiv

/// A pinned volume set that is rechecked around every operation that reads it
/// (extraction, Open, Quick Look and drag-out).
protocol ArchiveVolumeSet: AnyObject, Sendable {
    func validate(_ cancellation: ArchiveCancellation) throws
}
extension SplitSevenZip: ArchiveVolumeSet {}

/// Read-only multipart RAR (`name.partN.rar`). Every volume is opened once relative
/// to the pinned folder, header-checked and kept open; Apple's system libarchive
/// RAR/RAR5 readers decode the volumes through descriptor callbacks (never a
/// concatenation) into a private TAR that the existing browse, extract, Open,
/// Quick Look and drag code reads. Every payload's CRC32 is verified independently.
final class MultipartRAR: ArchiveVolumeSet, @unchecked Sendable {
    /// Physical input and decoded output share the existing 20 GiB budget.
    static let maximumPhysicalSize: UInt64 = 20 << 30
    let spool: UnlockedArchive
    let physicalSize: UInt64
    let volumeCount: Int
    let version: Int
    let missingChecksum: Bool
    let entryMetadata: [String: ArchiveEntryMetadata]
    private let volumes: OpaquePointer
    private let lock = NSLock()

    /// Name rule only (`<stem>.part<1–4 digits>.rar`, any letter case); content decides.
    static func matches(_ url: URL) -> Bool {
        url.isFileURL && arkiv_rar_volume_name(url.standardizedFileURL.path) != 0
    }
    /// A `.partN.rar` name whose RAR main header marks a volume. Ordinary single RARs
    /// that happen to be named `.part1.rar` keep the single-archive path.
    static func isVolume(_ url: URL) -> Bool {
        matches(url) && arkiv_rar_volume_candidate(physical(url).path) == 1
    }
    private static func physical(_ url: URL) -> URL {
        var source = url.standardizedFileURL
        #if os(macOS)
        if source.path.hasPrefix("/var/") || source.path.hasPrefix("/tmp/") { source = URL(fileURLWithPath: "/private" + source.path) }
        #endif
        return source
    }
    private static var limits: arkiv_limits { arkiv_limits(max_entries: 100_000, max_bytes: 20 * 1024 * 1024 * 1024) }
    private static func open(_ url: URL, cancellation: ArchiveCancellation) throws -> OpaquePointer {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost", url.query == nil, url.fragment == nil else {
            throw ArchiveFailure.message("Choose local RAR volumes.")
        }
        var pointer: OpaquePointer?
        var error = [CChar](repeating: 0, count: 1024)
        let result = arkiv_rar_volumes_open(physical(url).path, maximumPhysicalSize, limits, cancellation.pointer, &pointer, &error, error.count)
        if result == 2 { throw ArchiveFailure.cancelled }
        guard result == 0, let pointer else {
            let detail = String(cString: error)
            throw VolumeFailure(code: result, detail: detail.isEmpty ? "Unsupported or unreadable RAR volumes." : detail)
        }
        return pointer
    }
    private static func decode(_ volumes: OpaquePointer, into output: URL?, cancellation: ArchiveCancellation,
                               progress: @escaping @Sendable (ArchiveProgress) -> Void,
                               metadata: EntryMetadataCollector?) -> (Int32, String) {
        let receiver = RARVolumeProgress(progress)
        var error = [CChar](repeating: 0, count: 1024)
        let code = arkiv_rar_volumes_decode(volumes, output?.path, limits, cancellation.pointer, { context, files, bytes in
            guard let context else { return }
            Unmanaged<RARVolumeProgress>.fromOpaque(context).takeUnretainedValue().callback(.init(files: files, bytes: bytes))
        }, Unmanaged.passUnretained(receiver).toOpaque(), metadata == nil ? nil : collectEntryMetadata,
            metadata.map { Unmanaged.passUnretained($0).toOpaque() }, &error, error.count)
        return withExtendedLifetime((receiver, metadata)) { (code, String(cString: error)) }
    }

    init(_ url: URL, cancellation: ArchiveCancellation, progress: @escaping @Sendable (ArchiveProgress) -> Void) throws {
        let volumes = try Self.open(url, cancellation: cancellation)
        do {
            spool = try UnlockedArchive(filename: "contents.tar")
            let collector = EntryMetadataCollector()
            let (code, detail) = Self.decode(volumes, into: spool.url, cancellation: cancellation, progress: progress, metadata: collector)
            if code == 2 { throw ArchiveFailure.cancelled }
            guard code == 0 || code == 11 else { throw VolumeFailure(code: code, detail: detail.isEmpty ? "The RAR volumes could not be decoded." : detail) }
            missingChecksum = code == 11
            entryMetadata = collector.values
        } catch {
            arkiv_volumes_free(volumes)
            throw error
        }
        self.volumes = volumes
        physicalSize = arkiv_volumes_size(volumes)
        volumeCount = Int(arkiv_volumes_count(volumes))
        version = Int(arkiv_rar_volumes_version(volumes))
    }

    /// Test Archive: decode every volume into a discard sink; nothing is written.
    static func test(_ url: URL, cancellation: ArchiveCancellation,
                     progress: @escaping @Sendable (ArchiveProgress) -> Void) throws -> ArchiveIntegrityResult {
        let volumes: OpaquePointer
        do { volumes = try open(url, cancellation: cancellation) }
        catch let failure as VolumeFailure {
            if failure.code == 1 { throw ArchiveFailure.message(failure.detail) }
            return ArchiveIntegrityResult(state: failure.code == 10 ? .missingVolume : failure.code == 8 ? .unsupportedMethod : .corrupt,
                                          detail: failure.detail)
        }
        defer { arkiv_volumes_free(volumes) }
        let (code, detail) = decode(volumes, into: nil, cancellation: cancellation, progress: progress, metadata: nil)
        let count = arkiv_volumes_count(volumes)
        switch code {
        case 0: return ArchiveIntegrityResult(state: .ok, detail: "All \(count) RAR volumes were read and every entry was decoded; every stored CRC32 matched.")
        case 11: return ArchiveIntegrityResult(state: .warning, detail: "All \(count) RAR volumes were decoded, but at least one entry has no stored CRC32. Complete content integrity cannot be confirmed.")
        case 7: return ArchiveIntegrityResult(state: .crcError, detail: "A RAR checksum does not match the decoded data.")
        case 8: return ArchiveIntegrityResult(state: .unsupportedMethod, detail: detail.isEmpty ? "The compression method is unsupported." : detail)
        case 6: return ArchiveIntegrityResult(state: .corrupt, detail: detail.isEmpty ? "RAR volume structure or data is damaged." : detail)
        case 2: throw ArchiveFailure.cancelled
        default: throw ArchiveFailure.message(detail.isEmpty ? "The RAR volumes could not be tested." : detail)
        }
    }

    func validate(_ cancellation: ArchiveCancellation) throws {
        lock.lock(); defer { lock.unlock() }
        var error = [CChar](repeating: 0, count: 1024)
        let code = arkiv_volumes_validate(volumes, cancellation.pointer, &error, error.count)
        if code == 2 { throw ArchiveFailure.cancelled }
        guard code == 0 else { throw VolumeFailure(code: code, detail: String(cString: error)) }
    }
    deinit { arkiv_volumes_free(volumes) }
}
private final class RARVolumeProgress {
    let callback: @Sendable (ArchiveProgress) -> Void
    init(_ callback: @escaping @Sendable (ArchiveProgress) -> Void) { self.callback = callback }
}
