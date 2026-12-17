import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import ArkivApp

@MainActor
final class FinderIconResolutionTests: XCTestCase {
    private let fileIcon = NSImage(size: NSSize(width: 1, height: 1))
    private let typeIcon = NSImage(size: NSSize(width: 2, height: 2))
    private let themeIcon = NSImage(size: NSSize(width: 3, height: 3))

    private func resolve(_ path: String, exists: Bool, types: inout [UTType]) -> NSImage {
        var seen: [UTType] = []
        let image = FinderOperationWindow.finderIcon(
            for: URL(fileURLWithPath: path), fileExists: { _ in exists },
            iconForFile: { _ in self.fileIcon }, iconForType: { seen.append($0); return self.typeIcon })
        types = seen
        return image
    }

    func testExistingArchiveUsesFinderFileIcon() {
        var types: [UTType] = []
        XCTAssertTrue(resolve("/tmp/a.zip", exists: true, types: &types) === fileIcon)
        XCTAssertTrue(types.isEmpty)
    }

    func testNewArchiveUsesContentTypeForExtension() {
        for name in ["a.zip", "a.7z", "a.tar.zst"] {
            var types: [UTType] = []
            XCTAssertTrue(resolve("/tmp/\(name)", exists: false, types: &types) === typeIcon)
            XCTAssertEqual(types, [UTType(filenameExtension: URL(fileURLWithPath: name).pathExtension)!], name)
        }
    }

    func testNewArchiveWithoutExtensionFallsBackToArchive() {
        var types: [UTType] = []
        XCTAssertTrue(resolve("/tmp/noext", exists: false, types: &types) === typeIcon)
        XCTAssertEqual(types, [.archive])
    }

    func testPasswordPromptIconDependsOnParent() {
        let url = URL(fileURLWithPath: "/tmp/a.zip")
        let finder = NSImage(size: NSSize(width: 9, height: 9))
        let window = NSWindow()
        let noParent = ArchivePasswordPrompt.icon(for: url, parent: nil, themeIcon: { _, _ in self.themeIcon }, finderIcon: { _ in finder })
        let withParent = ArchivePasswordPrompt.icon(for: url, parent: window, themeIcon: { _, _ in self.themeIcon }, finderIcon: { _ in finder })
        let fallback = ArchivePasswordPrompt.icon(for: url, parent: window, themeIcon: { _, _ in nil }, finderIcon: { _ in finder })
        XCTAssertTrue(noParent === finder)
        XCTAssertTrue(withParent === themeIcon)
        XCTAssertTrue(fallback === finder)
    }
}
