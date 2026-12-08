import AppKit

/// Arkiv's in-app licence information: the About panel credits and the
/// bundled notice files in `Contents/Resources`.
enum LegalNotices {
    static let licenceIdentifier = "GPL-3.0-or-later"
    static let licenceFile = "LICENSE.txt"
    static let noticeFile = "NOTICE.txt"
    static let noticesFile = "ThirdPartyNotices.txt"
    static let sourceURL = URL(string: "https://github.com/ish4ra/Arkiv")!

    /// The readable file inside `Contents/Resources`, or nil when running unbundled.
    static func resource(_ name: String, in resources: URL? = Bundle.main.resourceURL) -> URL? {
        guard let resources else { return nil }
        let url = resources.appendingPathComponent(name)
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }

    static func credits() -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.paragraphSpacing = 6
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        let text = NSMutableAttributedString(string: """
            Arkiv is free software under the GNU General Public License v3 or later (\(licenceIdentifier)), with NO WARRANTY.

            It bundles or links 7-Zip (LGPL-2.1-or-later), Zstandard (BSD-3-Clause) and Sparkle (MIT), and uses the macOS system libarchive, liblzma, libbz2 and zlib.

            See Arkiv › Licences and Acknowledgements… for the full notices.

            """, attributes: attributes)
        let link = "Source code: github.com/ish4ra/Arkiv"
        var linkAttributes = attributes
        linkAttributes[.link] = sourceURL
        text.append(NSAttributedString(string: link, attributes: linkAttributes))
        return text
    }
}
