import AppKit

/// Arkiv's licence and third-party notices as shown in the app.
/// scripts/build-app.sh packages the texts into Contents/Resources;
/// scripts/verify-app.sh checks they are present.
enum LegalNotices {
    static let licenceIdentifier = "GPL-3.0-or-later"
    static let licenceFile = "LICENSE.txt"
    static let noticesFile = "THIRD-PARTY-NOTICES.txt"
    static let sourceURL = URL(string: "https://github.com/ish4ra/Arkiv")!

    /// A packaged notice file, or nil when the resources folder does not contain it
    /// (for example, a test or `swift run` build that was not packaged).
    static func resource(_ name: String, in resources: URL? = Bundle.main.resourceURL) -> URL? {
        guard let url = resources?.appendingPathComponent(name, isDirectory: false),
              FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }

    /// Credits for the standard About panel. Dynamic system colours keep the text
    /// readable in both light and dark appearances.
    static func credits() -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph
        ]
        let text = NSMutableAttributedString(string: """
            Arkiv is free software, licensed under the GNU General Public License, \
            version 3 or (at your option) any later version (\(licenceIdentifier)). \
            It comes with ABSOLUTELY NO WARRANTY.

            Arkiv includes 7-Zip (LGPL-2.1-or-later), Zstandard (BSD) and Sparkle (MIT), \
            and uses the libarchive, liblzma, libbz2 and zlib libraries supplied with macOS. \
            Choose Arkiv › Licences and Acknowledgements for the full texts.


            """, attributes: body)
        var link = body
        link[.link] = sourceURL
        text.append(NSAttributedString(string: "Source code: github.com/ish4ra/Arkiv", attributes: link))
        return text
    }
}

extension AppDelegate {
    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: LegalNotices.credits()])
    }

    @objc func showLegalNotices(_ sender: Any?) {
        guard let notices = LegalNotices.resource(LegalNotices.noticesFile) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.open(notices)
    }
}
