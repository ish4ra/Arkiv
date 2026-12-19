import AppKit
import Darwin
import UniformTypeIdentifiers

/// The icon Finder draws for an archive, for Arkiv's Finder-facing panels and
/// prompts (Extracting, Testing, Compressing, Finder-initiated password prompts).
///
/// Finder draws, in order: a custom icon stored on the file; the
/// `CFBundleTypeIconFile` that the file's default application declares for its
/// content type; otherwise the system icon for the type. When Arkiv is the
/// default application, that document icon is Arkiv's bundled Seal Dark ICNS.
///
/// `NSWorkspace.icon(forFile:)` cannot be used for that case. Asked from inside
/// Arkiv, Icon Services keeps returning the system (Archive Utility) icon for
/// types macOS declares itself, such as `public.zip-archive`, even while Finder
/// draws Arkiv's icon for the same file; CI saw the same result in fresh
/// processes (docs/document-icons.md). So Arkiv reads the default handler from
/// Launch Services and, when that is Arkiv, loads its own bundled document icon,
/// exactly the file Finder uses. The in-app Document Icon Theme is never used.
struct FinderArchiveIcon {
    /// Whether the archive exists on disk yet (it does not while compressing).
    var fileExists: (URL) -> Bool
    /// Whether the file carries its own custom icon, which Finder draws first.
    var hasCustomIcon: (URL) -> Bool
    /// The content type Launch Services assigns to the file or file name.
    var contentType: (URL, _ exists: Bool) -> UTType?
    /// Whether Arkiv is the application Finder would open this file or type with.
    var arkivIsDefaultHandler: (URL, _ exists: Bool, UTType) -> Bool
    /// Arkiv's bundled document icon declared for this type, if any.
    var bundledDocumentIcon: (UTType) -> NSImage?
    /// Icon Services' icon for an existing file (custom icons, other apps' icons).
    var iconForFile: (URL) -> NSImage
    /// Icon Services' icon for a type, for an archive not yet created.
    var iconForType: (UTType) -> NSImage

    func icon(for archive: URL) -> NSImage {
        let exists = fileExists(archive)
        let custom = exists && hasCustomIcon(archive)
        let type = contentType(archive, exists)
        if !custom, let type, arkivIsDefaultHandler(archive, exists, type), let image = bundledDocumentIcon(type) {
            return image
        }
        if exists { return iconForFile(archive) }
        return iconForType(type ?? .archive)
    }
}

extension FinderArchiveIcon {
    static let live = FinderArchiveIcon(
        fileExists: { FileManager.default.fileExists(atPath: $0.path) },
        hasCustomIcon: { FinderArchiveIcon.hasCustomIconFlag(at: $0) },
        contentType: { url, exists in
            if exists, let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType { return type }
            let ext = url.pathExtension
            return ext.isEmpty ? nil : UTType(filenameExtension: ext)
        },
        arkivIsDefaultHandler: { url, exists, type in
            let handler = exists ? NSWorkspace.shared.urlForApplication(toOpen: url)
                                 : NSWorkspace.shared.urlForApplication(toOpen: type)
            return FinderArchiveIcon.isArkiv(handler)
        },
        bundledDocumentIcon: { BundledDocumentIcons.shared.icon(for: $0) },
        iconForFile: { NSWorkspace.shared.icon(forFile: $0.path) },
        iconForType: { NSWorkspace.shared.icon(for: $0) })

    /// The handler is this app when it has this app's bundle identifier; Launch
    /// Services binds defaults by identifier, whichever copy is registered.
    static func isArkiv(_ handler: URL?, bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> Bool {
        guard let handler, let bundleIdentifier else { return false }
        return Bundle(url: handler)?.bundleIdentifier == bundleIdentifier
    }

    /// Finder's `kHasCustomIcon` flag (0x0400) in the file's FinderInfo.
    /// Reads 32 bytes of metadata only; never the file's contents.
    static func hasCustomIconFlag(at url: URL) -> Bool {
        let size = 32
        var info = [UInt8](repeating: 0, count: size)
        let read = url.withUnsafeFileSystemRepresentation { path -> Int in
            guard let path else { return -1 }
            return getxattr(path, "com.apple.FinderInfo", &info, size, 0, 0)
        }
        return hasCustomIconFlag(finderInfo: read == size ? info : [])
    }

    static func hasCustomIconFlag(finderInfo: [UInt8]) -> Bool {
        guard finderInfo.count >= 10 else { return false }
        return (UInt16(finderInfo[8]) << 8 | UInt16(finderInfo[9])) & 0x0400 != 0
    }
}

/// Arkiv's own Finder document icons, resolved the way Launch Services does:
/// the `CFBundleDocumentTypes` entry whose `LSItemContentTypes` names the
/// file's type supplies `CFBundleTypeIconFile`.
final class BundledDocumentIcons {
    static let shared = BundledDocumentIcons(
        documentTypes: Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? [],
        iconURL: { name in
            let file = name as NSString
            let ext = file.pathExtension.isEmpty ? "icns" : file.pathExtension
            return Bundle.main.url(forResource: file.deletingPathExtension, withExtension: ext)
        })

    private let entries: [(types: [UTType], icon: String)]
    private let iconURL: (String) -> URL?
    private var cache: [String: NSImage] = [:]

    init(documentTypes: [[String: Any]], iconURL: @escaping (String) -> URL?) {
        entries = documentTypes.compactMap { entry in
            guard let icon = entry["CFBundleTypeIconFile"] as? String, !icon.isEmpty,
                  let identifiers = entry["LSItemContentTypes"] as? [String] else { return nil }
            // Arkiv imports most of these types, so build each from its identifier
            // even when Launch Services has not registered that declaration yet.
            return (identifiers.map { UTType(importedAs: $0) }, icon)
        }
        self.iconURL = iconURL
    }

    /// The icon file name declared for `type`: an exact type match first, then
    /// a declared type that `type` conforms to.
    func iconFileName(for type: UTType) -> String? {
        entries.first { entry in entry.types.contains(type) }?.icon
            ?? entries.first { entry in entry.types.contains { type.conforms(to: $0) } }?.icon
    }

    /// Shared, never resized: callers size it through `NSImageView` or `NSAlert`.
    func icon(for type: UTType) -> NSImage? {
        guard let name = iconFileName(for: type) else { return nil }
        if let image = cache[name] { return image }
        guard let url = iconURL(name), let image = NSImage(contentsOf: url) else { return nil }
        cache[name] = image
        return image
    }
}
