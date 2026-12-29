import Foundation

/// The one list of archive names Finder actions accept. The Finder Sync menu,
/// the URL handoff, Services, Test Archive and the output folder name all use
/// it, so none of them can drift from the others. Names only: the engine still
/// identifies the format from the file's content.
///
/// Matching is ASCII, case-insensitive, longest suffix first, and always needs
/// something before the suffix. Legacy and generic volume suffixes (`.r00`,
/// `.z01`, `.zip.001`, a bare `.001`) are never accepted.
public enum FinderArchiveName {
    /// The suffixes macOS sees as a file's own extension.
    public static let singleSuffixes = ["zip", "tar", "7z", "rar", "gz", "bz2", "xz", "zst",
                                        "tgz", "tbz2", "tbz", "txz", "tzst"]
    public static let compoundSuffixes = ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"]

    public static func isSupported(_ filename: String) -> Bool { stem(of: filename) != nil }

    /// `filename` without its archive suffix, or nil when it is not a name
    /// Finder actions support.
    public static func stem(of filename: String) -> String? {
        let name = Array(filename.utf8)
        // Every suffix starts at an ASCII dot, so the cut never splits a character.
        guard let length = suffixLength(name.map(asciiLowercased)), length < name.count else { return nil }
        return String(decoding: name.dropLast(length), as: UTF8.self)
    }

    private static func suffixLength(_ name: [UInt8]) -> Int? {
        if let length = splitSevenZipSuffixLength(name) ?? rarVolumeSuffixLength(name) { return length }
        for suffix in compoundSuffixes + singleSuffixes {
            let bytes = Array(("." + suffix).utf8)
            if name.count > bytes.count, name.suffix(bytes.count).elementsEqual(bytes) { return bytes.count }
        }
        return nil
    }

    /// `.7z.<digits>`: the engine's split 7z rule (`SplitSevenZip.matches`).
    private static func splitSevenZipSuffixLength(_ name: [UInt8]) -> Int? {
        let digits = trailingDigits(name[...])
        let marker = Array(".7z.".utf8)
        guard digits > 0, name.count > marker.count + digits,
              name.dropLast(digits).suffix(marker.count).elementsEqual(marker) else { return nil }
        return marker.count + digits
    }

    /// `.part<1–4 digits>.rar`: the engine's multipart RAR rule.
    private static func rarVolumeSuffixLength(_ name: [UInt8]) -> Int? {
        let end = Array(".rar".utf8), marker = Array(".part".utf8)
        guard name.suffix(end.count).elementsEqual(end) else { return nil }
        let rest = name.dropLast(end.count)
        let digits = trailingDigits(rest)
        guard (1...4).contains(digits), rest.count > marker.count + digits,
              rest.dropLast(digits).suffix(marker.count).elementsEqual(marker) else { return nil }
        return marker.count + digits + end.count
    }

    private static func trailingDigits(_ name: ArraySlice<UInt8>) -> Int {
        name.reversed().prefix { (0x30...0x39).contains($0) }.count
    }
    private static func asciiLowercased(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }
}
