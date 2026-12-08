import AppKit
import XCTest
@testable import ArkivApp

final class LegalNoticesTests: XCTestCase {
    func testCreditsStateLicenceWarrantyAndSourceLink() {
        let credits = LegalNotices.credits()
        let text = credits.string
        XCTAssertTrue(text.contains("GPL-3.0-or-later"))
        XCTAssertTrue(text.contains("NO WARRANTY"))
        XCTAssertTrue(text.contains("Licences and Acknowledgements"))
        var links: [URL] = []
        credits.enumerateAttribute(.link, in: NSRange(location: 0, length: credits.length)) { value, _, _ in
            if let url = value as? URL { links.append(url) }
        }
        XCTAssertEqual(links.map(\.absoluteString), ["https://github.com/ish4ra/Arkiv"])
    }

    func testResourceResolvesExistingFileAndRejectsMissing() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("notice".utf8).write(to: directory.appendingPathComponent(LegalNotices.noticesFile))
        XCTAssertEqual(LegalNotices.resource(LegalNotices.noticesFile, in: directory)?.lastPathComponent, LegalNotices.noticesFile)
        XCTAssertNil(LegalNotices.resource("Missing.txt", in: directory))
        XCTAssertNil(LegalNotices.resource(LegalNotices.noticesFile, in: nil))
    }
}
