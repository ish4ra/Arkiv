import Foundation
import CArkiv

public final class ArchiveCancellation: @unchecked Sendable {
    let pointer: OpaquePointer
    public init() { pointer = arkiv_cancel_new()! }
    deinit { arkiv_cancel_free(pointer) }
    public func cancel() { arkiv_cancel_set(pointer) }
    public var isCancelled: Bool { arkiv_cancel_is_set(pointer) != 0 }
}
public struct ArchiveProgress: Sendable {
    public let files: UInt64
    public let bytes: UInt64
}
public enum ArchiveFailure: Error, LocalizedError {
    case message(String), cancelled, passwordRequired, wrongPassword
    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .passwordRequired: return "Enter the archive password."
        case .wrongPassword: return "The password is incorrect or the encrypted archive is damaged."
        case .cancelled: return "Operation cancelled."
        }
    }
}
private struct CompressedStreamUnsupported: LocalizedError {
    var errorDescription: String? { "Compressed stream exceeds the supported expansion/memory budget or uses an unsupported integrity check." }
}
public struct ArchiveSnapshot: Sendable {
    public let url: URL
    public let entries: [ArchiveEntry]
    let stamp: SourceStamp
    let unlocked: UnlockedArchive?
    public internal(set) var sevenEncryptionPolicy: SevenZipEncryptionPolicy? = nil
    public internal(set) var metadata: ArchiveMetadata? = nil
    var sourceLease: ArchiveOpenedFileLease? = nil
    var splitSeven: SplitSevenZip? = nil
    var multipartRAR: MultipartRAR? = nil
    var encryptedZIP: UnlockedArchive? = nil
    var compressedTAR: UnlockedArchive? = nil
    var streamChecksum: Bool? = nil
    var standalone: StandaloneStream? = nil
    var backingURL: URL { standalone?.spool.url ?? multipartRAR?.spool.url ?? encryptedZIP?.url ?? compressedTAR?.url ?? unlocked?.url ?? url }
    var volumeSet: ArchiveVolumeSet? { splitSeven ?? multipartRAR }
    /// Read-only volume sets: split 7z and multipart RAR.
    public var isMultipart: Bool { volumeSet != nil }
    func validateVolumes(_ cancellation: ArchiveCancellation) throws { try volumeSet?.validate(cancellation) }
    public var index: ArchiveIndex { ArchiveIndex(entries: entries) }
}
func validateArchivePassword(_ password: String?) throws {
    if let password, password.isEmpty || password.utf8.count > 1024 || password.utf8.contains(0) {
        throw ArchiveFailure.message("Use a password of 1–1024 UTF-8 bytes without null characters.")
    }
}
/// The private plaintext spool is retained only by live snapshots, never the password.
final class UnlockedArchive: @unchecked Sendable {
    let directory: URL
    let url: URL
    init(filename: String = "contents.tar") throws {
        var root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        #if os(macOS)
        // Foundation can retain /var or /tmp even after resolving symlinks.
        // Match the trusted system-alias handling used by Open/creation so the
        // strict metadata reader can open every ancestor with O_NOFOLLOW.
        if root.path == "/var" || root.path.hasPrefix("/var/") || root.path == "/tmp" || root.path.hasPrefix("/tmp/") {
            root = URL(fileURLWithPath: "/private" + root.path, isDirectory: true)
        }
        #endif
        directory = root.appendingPathComponent("arkiv-unlocked-" + UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit { try? FileManager.default.removeItem(at: directory) }
}
struct SourceStamp: Equatable, Sendable {
    let size: UInt64
    let modified: Date
    let inode: UInt64
    init(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let date = attributes[.modificationDate] as? Date,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw ArchiveFailure.message("Choose a regular archive file.")
        }
        self.size = size.uint64Value; modified = date; self.inode = inode.uint64Value
    }
}
public protocol ArchiveEngine: Sendable {
    func test(_ url: URL, cancellation: ArchiveCancellation, password: String?,
              progress: @escaping @Sendable (ArchiveProgress) -> Void) throws -> ArchiveIntegrityResult
    func inspect(_ url: URL, cancellation: ArchiveCancellation) throws -> ArchiveSnapshot
    func extract(_ snapshot: ArchiveSnapshot, ids: [Int64]?, into parent: URL,
                 cancellation: ArchiveCancellation,
                 progress: @escaping @Sendable (ArchiveProgress) -> Void) throws -> URL
}
private final class EntryCollector {
    var entries: [ArchiveEntry] = []
}
final class EntryMetadataCollector {
    var values: [String: ArchiveEntryMetadata] = [:]
}
let collectEntryMetadata: arkiv_metadata_callback = { context,path,packed,time,method,encrypted,crc,mode,attrs in
    guard let context, let path, let name = String(validatingUTF8:path) else { return }
    let collector = Unmanaged<EntryMetadataCollector>.fromOpaque(context).takeUnretainedValue()
    let key = name.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
    let old = collector.values[key] ?? .init()
    collector.values[key] = .init(packedSize:packed >= 0 ? UInt64(packed) : old.packedSize,
        modificationTime:time.isFinite ? Date(timeIntervalSince1970:time) : old.modificationTime,
        compressionMethod:method.flatMap { String(validatingUTF8:$0) } ?? old.compressionMethod,
        encrypted:encrypted >= 0 ? encrypted != 0 : old.encrypted,
        crc32:crc >= 0 ? UInt32(crc) : old.crc32, posixMode:mode >= 0 ? UInt32(mode) : old.posixMode, storedAttributes:attrs >= 0 ? UInt32(attrs) : old.storedAttributes)
}
public struct ArchiveExtractionWarning: Equatable, Sendable {
    public let path: String
    public let reason: String
}
public struct ArchiveExtractionReport: Sendable {
    public let url: URL
    public let warnings: [ArchiveExtractionWarning]
}
private final class ProgressReceiver {
    var warnings: [ArchiveExtractionWarning] = []
    let callback: @Sendable (ArchiveProgress) -> Void
    init(_ callback: @escaping @Sendable (ArchiveProgress) -> Void) { self.callback = callback }
}
public struct LibArchiveEngine: ArchiveEngine {
    public init() {}
    public static var version: String { String(cString: arkiv_backend_version()) }
    // Conservative initial safety budgets. No silent unlimited mode.
    private var limits: arkiv_limits { arkiv_limits(max_entries: 100_000, max_bytes: 20 * 1024 * 1024 * 1024) }
    private func check(_ result: Int32, _ error: [CChar]) throws {
        if result == 4 { throw ArchiveFailure.passwordRequired }
        if result == 5 { throw ArchiveFailure.wrongPassword }
        if result == 2 { throw ArchiveFailure.cancelled }
        if result == 12 { throw ArchiveFailure.message("ZIP authentication failed. The password or encrypted data may be damaged. No output was published.") }
        if result != 0 { throw ArchiveFailure.message(String(cString: error)) }
    }
    /// Content recognition only. Recognized but malformed containers still need
    /// inspection, and must not silently fall back to a default archive app.
    public func isArchiveCandidate(_ url: URL, cancellation: ArchiveCancellation) throws -> Bool {
        if cancellation.isCancelled { throw ArchiveFailure.cancelled }
        _ = try SourceStamp(url)
        let result = arkiv_archive_candidate(url.path)
        if cancellation.isCancelled { throw ArchiveFailure.cancelled }
        guard result >= 0 else { throw ArchiveFailure.message("Cannot read the temporary file.") }
        return result != 0 || SplitSevenZip.matches(url) || MultipartRAR.isVolume(url)
    }
    public func inspect(_ url: URL, cancellation: ArchiveCancellation) throws -> ArchiveSnapshot {
        try inspect(url, cancellation: cancellation, password: nil)
    }
    public func inspect(_ url: URL, cancellation: ArchiveCancellation, password: String?,
                        progress: @escaping @Sendable (ArchiveProgress) -> Void = { _ in }) throws -> ArchiveSnapshot {
        try validateArchivePassword(password)
        if MultipartRAR.isVolume(url) {
            let volumes = try MultipartRAR(url, cancellation: cancellation, progress: progress)
            let stamp = try SourceStamp(url)
            let inner = try inspect(volumes.spool.url, cancellation: cancellation, password: nil, progress: progress)
            try volumes.validate(cancellation)
            let key = { (path: String) in path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            let counts = Dictionary(grouping: inner.entries, by: { key($0.path) }).mapValues(\.count)
            let entries = inner.entries.map { entry -> ArchiveEntry in
                // Header evidence from the volumes, never the private TAR spool.
                let raw = counts[key(entry.path)] == 1 ? (volumes.entryMetadata[key(entry.path)] ?? .init()) : .init()
                let metadata = entry.kind == .file ? raw : ArchiveEntryMetadata(modificationTime: raw.modificationTime, posixMode: raw.posixMode, storedAttributes: raw.storedAttributes)
                return ArchiveEntry(id: entry.id, path: entry.path, size: entry.size, kind: entry.kind, metadata: metadata)
            }
            var snapshot = ArchiveSnapshot(url: url, entries: entries, stamp: stamp, unlocked: nil)
            snapshot.multipartRAR = volumes
            let methods = Array(Set(entries.compactMap { $0.metadata.compressionMethod })).sorted().joined(separator: ", ")
            snapshot.metadata = ArchiveMetadata(url: url, physicalSize: volumes.physicalSize, entries: entries,
                format: "\(volumes.version == 5 ? "RAR5" : "RAR") (multipart, \(volumes.volumeCount) volumes)",
                methods: methods.isEmpty ? nil : methods, solid: false, dataEncrypted: false, headersEncrypted: false, multipart: true)
            if cancellation.isCancelled { throw ArchiveFailure.cancelled }
            guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Archive changed while reading. Reopen it.") }
            return snapshot
        }
        if SplitSevenZip.matches(url) {
            let volumes = try SplitSevenZip(url,cancellation:cancellation,progress:progress)
            let stamp = try SourceStamp(url)
            let inner = try inspect(volumes.spool.url,cancellation:cancellation,password:password,progress:progress)
            try volumes.validate(cancellation)
            var snapshot = ArchiveSnapshot(url:url,entries:inner.entries,stamp:stamp,unlocked:inner.unlocked)
            snapshot.splitSeven = volumes
            let m = inner.metadata
            snapshot.metadata = ArchiveMetadata(url:url,physicalSize:volumes.physicalSize,entries:inner.entries,format:"7z (split volumes)",methods:m?.compressionMethods,solid:m?.solid,dataEncrypted:m?.dataEncrypted,headersEncrypted:m?.headersEncrypted,multipart:true)
            return snapshot
        }
        let stamp = try SourceStamp(url)
        var compressedTAR: UnlockedArchive?
        var checksum: Int32 = -1
        let compression = arkiv_compression_kind(url.path)
        var unlocked: UnlockedArchive?
        var encryptedZIP: UnlockedArchive?
        var sevenURL = url.standardizedFileURL
        #if os(macOS)
        // Match creation's trusted system aliases without resolving arbitrary links.
        if sevenURL.path == "/var" || sevenURL.path.hasPrefix("/var/") || sevenURL.path == "/tmp" || sevenURL.path.hasPrefix("/tmp/") {
            sevenURL = URL(fileURLWithPath: "/private" + sevenURL.path)
        }
        #endif
        let zipEncryption = arkiv_zip_encryption(sevenURL.path)
        if zipEncryption < 0 { throw ArchiveFailure.message("Unsupported or inconsistent ZIP encryption/layout.") }
        if zipEncryption == 1 {
            let session = try UnlockedArchive()
            let receiver = ProgressReceiver(progress)
            let result = arkiv_unlock_zip_aes(sevenURL.path, session.url.path, password, limits, cancellation.pointer, { context, files, bytes in
                guard let context else { return }
                Unmanaged<ProgressReceiver>.fromOpaque(context).takeUnretainedValue().callback(.init(files:files,bytes:bytes))
            }, Unmanaged.passUnretained(receiver).toOpaque())
            try check(result, Array("Cannot authenticate and safely read this AES ZIP.\0".utf8).map { CChar(bitPattern:$0) })
            encryptedZIP = session
        }
        if arkiv_is_seven(sevenURL.path) != 0 {
            let session = try UnlockedArchive()
            let result = arkiv_unlock_seven(sevenURL.path, session.url.path, password, cancellation.pointer)
            try check(result, Array("Cannot safely read the 7z archive.\0".utf8).map { CChar(bitPattern: $0) })
            unlocked = session
        }
        if compression != 0 {
            let spool = try UnlockedArchive(filename: "contents.decoded")
            let receiver = ProgressReceiver(progress)
            let code = arkiv_decompress_stream_inspect(sevenURL.path, spool.url.path, limits.max_bytes, cancellation.pointer, { context, files, bytes in
                guard let context else { return }
                Unmanaged<ProgressReceiver>.fromOpaque(context).takeUnretainedValue().callback(.init(files: files, bytes: bytes))
            }, Unmanaged.passUnretained(receiver).toOpaque(), &checksum)
            if code == 2 { throw ArchiveFailure.cancelled }
            if code == 8 { throw CompressedStreamUnsupported() }
            guard code == 0 else { throw ArchiveFailure.message("Compressed stream is damaged, unsupported, or exceeds decompression limits.") }
            let tar = arkiv_tar_candidate(spool.url.path)
            guard tar >= 0 else { throw ArchiveFailure.message("The decoded data is unavailable.") }
            if tar == 0 {
                guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Compressed file changed while reading. Reopen it.") }
                let decodedStamp = try SourceStamp(spool.url)
                let name = try StandaloneStream.outputName(for: url)
                let codec = StandaloneStream.codecName(compression)
                let entry = ArchiveEntry(id: 0, path: name, size: Int64(decodedStamp.size), kind: .file,
                                         metadata: .init(compressionMethod: codec))
                var snapshot = ArchiveSnapshot(url: url, entries: [entry], stamp: stamp, unlocked: nil)
                snapshot.streamChecksum = checksum == 1
                snapshot.standalone = StandaloneStream(spool: spool, stamp: decodedStamp, entry: entry)
                snapshot.metadata = ArchiveMetadata(url: url, physicalSize: stamp.size, entries: [entry], format: codec, methods: codec)
                if cancellation.isCancelled { throw ArchiveFailure.cancelled }
                return snapshot
            }
            guard arkiv_tar_terminated(spool.url.path) != 0 else {
                throw ArchiveFailure.message("The compressed TAR has missing or invalid termination blocks.")
            }
            compressedTAR = spool
        }
        let backing = encryptedZIP?.url ?? compressedTAR?.url ?? unlocked?.url ?? url
        let collector = EntryCollector()
        let context = Unmanaged.passUnretained(collector).toOpaque()
        var error = [CChar](repeating: 0, count: 256)
        var detectedFormat = [CChar](repeating:0,count:128)
        let result = arkiv_list_metadata(backing.path, limits, cancellation.pointer, { context, id, path, size, kind in
            guard let context, let path, let name = String(validatingUTF8: path) else { return 1 }
            let collector = Unmanaged<EntryCollector>.fromOpaque(context).takeUnretainedValue()
            collector.entries.append(ArchiveEntry(id: id, path: name, size: size,
                kind: kind == 1 ? .file : kind == 2 ? .directory : kind == 3 ? .symbolicLink : kind == 4 ? .hardLink : .unsupported))
            return 0
        }, context, &error, error.count, &detectedFormat, detectedFormat.count)
        try check(result, error)
        if compressedTAR != nil, arkiv_archive_is_tar(backing.path) == 0 {
            throw ArchiveFailure.message("The compressed stream does not contain a TAR archive.")
        }
        guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Archive changed while reading. Reopen it.") }
        let evidence = EntryMetadataCollector()
        let metadataContext = Unmanaged.passUnretained(evidence).toOpaque()
        var metadataResult: Int32
        if unlocked != nil {
            let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
            metadataResult = arkiv_seven_entries(handle.fileDescriptor,password,collectEntryMetadata,metadataContext)
        } else { metadataResult = arkiv_entry_metadata(backing.path,collectEntryMetadata,metadataContext) }
        if encryptedZIP != nil {
            metadataResult = arkiv_zip_aes_entries(sevenURL.path,collectEntryMetadata,metadataContext)
        }
        if metadataResult == 0 {
            let counts = Dictionary(grouping:collector.entries,by:{ $0.path.trimmingCharacters(in:CharacterSet(charactersIn:"/")) }).mapValues(\.count)
            collector.entries = collector.entries.map { entry in
                let key = entry.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
                let raw = counts[key] == 1 ? (evidence.values[key] ?? .init()) : .init()
                let metadata = entry.kind == .file ? raw : ArchiveEntryMetadata(modificationTime:raw.modificationTime,posixMode:raw.posixMode,storedAttributes:raw.storedAttributes)
                return ArchiveEntry(id:entry.id,path:entry.path,size:entry.size,kind:entry.kind,metadata:metadata)
            }
        }
        var snapshot = ArchiveSnapshot(url: url, entries: collector.entries, stamp: stamp, unlocked: unlocked)
        snapshot.compressedTAR = compressedTAR
        snapshot.encryptedZIP = encryptedZIP
        if compressedTAR != nil { snapshot.streamChecksum = checksum == 1 }
        if unlocked != nil, password != nil {
            // Non-secret UI eligibility only. Every edit still asks for a fresh
            // password and validates the pinned original; never retain it here.
            snapshot.sevenEncryptionPolicy = try? SevenZipPolicyInspector().inspect(snapshot, password: password, cancellation: cancellation)
            if cancellation.isCancelled { throw ArchiveFailure.cancelled }
            guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Archive changed while inspecting encryption policy.") }
        }
        var methods: String?, solid: Bool?, dataEncrypted: Bool?, headersEncrypted: Bool?
        if unlocked != nil {
            let handle = try FileHandle(forReadingFrom:url)
            defer { try? handle.close() }
            var flags: UInt32 = 0
            var summary = [CChar](repeating:0,count:2048)
            if arkiv_seven_metadata(handle.fileDescriptor,password,&flags,&summary,summary.count) == 0 {
                let text = String(cString:summary); methods = text.isEmpty ? nil : text
                solid = flags & 32 != 0; dataEncrypted = flags & 1 != 0; headersEncrypted = flags & 2 != 0
            }
        }
        if encryptedZIP != nil {
            dataEncrypted = true; headersEncrypted = false
            methods = Array(Set(collector.entries.compactMap { $0.metadata.compressionMethod })).sorted().joined(separator:", ")
        }
        let formatName = compression == 0 ? String(cString:detectedFormat) : "TAR (" + [1:"gzip",2:"bzip2",3:"xz",4:"zstd"][compression, default:"unknown"] + ")"
        let admittedRAR = formatName.uppercased().hasPrefix("RAR")
        if admittedRAR {
            methods = Array(Set(collector.entries.compactMap { $0.metadata.compressionMethod })).sorted().joined(separator: ", ")
            solid = false; dataEncrypted = false; headersEncrypted = false
        }
        snapshot.metadata = ArchiveMetadata(url:url,physicalSize:stamp.size,entries:collector.entries,
            format:encryptedZIP != nil ? "ZIP (WinZip AES)" : unlocked != nil ? "7z" : (formatName.isEmpty ? nil : formatName),methods:methods,
            solid:solid,dataEncrypted:dataEncrypted,headersEncrypted:headersEncrypted,multipart:admittedRAR ? false : nil)
        if cancellation.isCancelled { throw ArchiveFailure.cancelled }
        guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Archive changed while reading metadata. Reopen it.") }
        return snapshot
    }
    public func extract(_ snapshot: ArchiveSnapshot, ids: [Int64]?, into parent: URL,
                        cancellation: ArchiveCancellation,
                        progress: @escaping @Sendable (ArchiveProgress) -> Void) throws -> URL {
        try extractReporting(snapshot, ids: ids, into: parent, cancellation: cancellation, progress: progress).url
    }
    public func extractReporting(_ snapshot: ArchiveSnapshot, ids: [Int64]?, into parent: URL,
                                 includeHardlinkDependencies: Bool = false,
                                 cancellation: ArchiveCancellation,
                                 progress: @escaping @Sendable (ArchiveProgress) -> Void) throws -> ArchiveExtractionReport {
        try snapshot.validateVolumes(cancellation)
        if let ids, ids.isEmpty { throw ArchiveFailure.message("Select an entry to extract.") }
        guard try SourceStamp(snapshot.url) == snapshot.stamp else {
            throw ArchiveFailure.message("Archive changed since it was opened. Reopen it.")
        }
        if let standalone = snapshot.standalone {
            guard snapshot.entries == [standalone.entry], ids == nil || ids == [0],
                  try SourceStamp(standalone.spool.url) == standalone.stamp else {
                throw ArchiveFailure.message("The decoded file or selection changed. Reopen it.")
            }
        } else {
            let fresh = try inspect(snapshot.backingURL, cancellation: cancellation)
            guard fresh.entries.map({ ArchiveEntry(id:$0.id,path:$0.path,size:$0.size,kind:$0.kind) }) == snapshot.entries.map({ ArchiveEntry(id:$0.id,path:$0.path,size:$0.size,kind:$0.kind) }) else {
                throw ArchiveFailure.message("Archive contents changed. Reopen it.")
            }
        }
        let manager = FileManager.default
        let staging = parent.appendingPathComponent(".arkiv-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let receiver = ProgressReceiver(progress)
        let retainedReceiver = Unmanaged.passRetained(receiver)
        defer { retainedReceiver.release() }
        let context = retainedReceiver.toOpaque()
        var error = [CChar](repeating: 0, count: 256)
        let callback: arkiv_progress_callback = { context, files, bytes in
            guard let context else { return }
            Unmanaged<ProgressReceiver>.fromOpaque(context).takeUnretainedValue()
                .callback(ArchiveProgress(files: files, bytes: bytes))
        }
        let warning: arkiv_warning_callback = { context, path, reason in
            guard let context, let path, let reason else { return }
            Unmanaged<ProgressReceiver>.fromOpaque(context).takeUnretainedValue().warnings.append(
                ArchiveExtractionWarning(path: String(cString: path), reason: String(cString: reason)))
        }
        let result: Int32
        if let standalone = snapshot.standalone {
            var physical = staging.standardizedFileURL
            #if os(macOS)
            if physical.path.hasPrefix("/var/") || physical.path.hasPrefix("/tmp/") {
                physical = URL(fileURLWithPath: "/private" + physical.path)
            }
            #endif
            result = arkiv_copy_regular(standalone.spool.url.path, physical.path, standalone.entry.path,
                                        limits.max_bytes, cancellation.pointer, callback, context)
            guard result == 0 || result == 2 else { throw ArchiveFailure.message("The decoded file could not be safely extracted.") }
            guard try SourceStamp(standalone.spool.url) == standalone.stamp else {
                throw ArchiveFailure.message("The decoded file changed. Output discarded.")
            }
        } else if let ids {
            result = ids.sorted().withUnsafeBufferPointer { buffer in
                let extract = includeHardlinkDependencies ? arkiv_extract_promised : arkiv_extract_with_warnings
                return extract(snapshot.backingURL.path, staging.path, buffer.baseAddress, buffer.count,
                    limits, cancellation.pointer, callback, warning, context, &error, error.count)
            }
        } else {
            result = arkiv_extract_with_warnings(snapshot.backingURL.path, staging.path, nil, 0,
                limits, cancellation.pointer, callback, warning, context, &error, error.count)
        }
        try check(result, error)
        try snapshot.validateVolumes(cancellation)
        guard try SourceStamp(snapshot.url) == snapshot.stamp else {
            throw ArchiveFailure.message("Archive changed during extraction. Output discarded.")
        }
        if cancellation.isCancelled { throw ArchiveFailure.cancelled }
        let destination = parent.appendingPathComponent("Arkiv Extracted " + UUID().uuidString, isDirectory: true)
        try manager.moveItem(at: staging, to: destination)
        return ArchiveExtractionReport(url: destination, warnings: receiver.warnings)
    }
}

public enum SevenZipBackend {
    public static var loadedLibraryURL: URL { URL(fileURLWithPath: String(cString: arkiv_seven_loaded_library())) }
}

public enum ArchiveIntegrityState: String, Sendable {
    case ok = "OK", warning = "Warning", corrupt = "Corrupt", crcError = "CRC Error"
    case authenticationFailed = "Authentication Failed"
    case wrongPassword = "Wrong Password", unsupportedMethod = "Unsupported Method", missingVolume = "Missing Volume"
}
public struct ArchiveIntegrityResult: Sendable {
    public let state: ArchiveIntegrityState
    public let detail: String
}
extension LibArchiveEngine {
    /// Verifies the original archive, including encrypted data, without extraction or publication.
    public func test(_ url: URL, cancellation: ArchiveCancellation, password: String? = nil,
                     progress: @escaping @Sendable (ArchiveProgress) -> Void = { _ in }) throws -> ArchiveIntegrityResult {
        try validateArchivePassword(password)
        if MultipartRAR.isVolume(url) {
            let stamp = try SourceStamp(url)
            let result = try MultipartRAR.test(url, cancellation: cancellation, progress: progress)
            guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Archive changed during testing.") }
            return result
        }
        if SplitSevenZip.matches(url) {
            do {
                let volumes = try SplitSevenZip(url,cancellation:cancellation,progress:progress)
                let result = try test(volumes.spool.url,cancellation:cancellation,password:password,progress:progress)
                try volumes.validate(cancellation)
                return result
            } catch let failure as VolumeFailure {
                return ArchiveIntegrityResult(state:failure.code == 10 ? .missingVolume : failure.code == 8 ? .unsupportedMethod : .corrupt,detail:failure.detail)
            }
        }
        let stamp = try SourceStamp(url)
        if arkiv_compression_kind(url.path) != 0 {
            do {
                let inspected = try inspect(url, cancellation: cancellation, password: nil, progress: progress)
                if inspected.standalone != nil {
                    guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Compressed file changed during testing.") }
                    if inspected.streamChecksum == false {
                        return ArchiveIntegrityResult(state: .warning, detail: "The complete ZSTD frame was decoded within limits. This frame has no content checksum; content integrity cannot be confirmed.")
                    }
                    return ArchiveIntegrityResult(state: .ok, detail: "The complete single-file stream was decoded within limits and its compression checksums verified.")
                }
                let result = try test(inspected.backingURL, cancellation: cancellation, progress: progress)
                guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Archive changed during testing.") }
                let detail = inspected.streamChecksum == false ? "ZSTD framing and bounded decompression verified; this frame has no content checksum. " : "Compressed-stream checksum and bounded decompression verified. "
                return ArchiveIntegrityResult(state: result.state, detail: detail + result.detail)
            } catch ArchiveFailure.cancelled { throw ArchiveFailure.cancelled }
              catch let error as CompressedStreamUnsupported { return ArchiveIntegrityResult(state: .unsupportedMethod, detail: error.localizedDescription) }
              catch { return ArchiveIntegrityResult(state: .corrupt, detail: error.localizedDescription) }
        }
        let receiver = ProgressReceiver(progress)
        let retained = Unmanaged.passRetained(receiver)
        defer { retained.release() }
        var error = [CChar](repeating: 0, count: 256)
        var source = url.standardizedFileURL
        #if os(macOS)
        if source.path.hasPrefix("/var/") || source.path.hasPrefix("/tmp/") { source = URL(fileURLWithPath: "/private" + source.path) }
        #endif
        let code = arkiv_test(source.path, password, limits, cancellation.pointer, { context, files, bytes in
            guard let context else { return }
            Unmanaged<ProgressReceiver>.fromOpaque(context).takeUnretainedValue().callback(ArchiveProgress(files: files, bytes: bytes))
        }, retained.toOpaque(), &error, error.count)
        guard try SourceStamp(url) == stamp else { throw ArchiveFailure.message("Archive changed during testing.") }
        let state: ArchiveIntegrityState
        let detail: String
        switch code {
        case 0: state = .ok; detail = "All archive entries were decoded and their available checksums verified."
        case 9: state = .warning; detail = "TAR structure and all payload bytes are readable. TAR has no payload checksum; content integrity cannot be confirmed."
        case 10: state = .missingVolume; detail = "This RAR is one volume of a multipart set. Open a volume named like name.part1.rar with every other volume in the same folder. Legacy .rar/.r00 sets and renamed volumes are unsupported."
        case 11: state = .warning; detail = "All RAR payloads were decoded, but at least one entry has no stored CRC32. Complete content integrity cannot be confirmed."
        case 12: state = .authenticationFailed; detail = "ZIP authentication failed. The password or encrypted data may be damaged. No output was published."
        case 6: state = .corrupt; detail = "Archive structure or data is damaged."
        case 7: state = .crcError; detail = "An archive checksum does not match the decoded data."
        case 8: state = .unsupportedMethod; detail = "The compression or encryption method is unsupported."
        case 5: throw ArchiveFailure.wrongPassword
        default: try check(code, error); throw ArchiveFailure.message("Unexpected integrity result.")
        }
        return ArchiveIntegrityResult(state: state, detail: detail)
    }
}
