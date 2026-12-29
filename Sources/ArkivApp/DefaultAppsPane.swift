import AppKit
import UniformTypeIdentifiers

/// Settings → Default App: which app opens each archive format, with one button
/// for all formats and one per format. Reading is automatic; changing is not.
final class DefaultAppsPane: NSView {
    private let apps: DefaultApps
    private let icon: (DefaultAppFormat) -> NSImage
    /// Called on the main thread after a change has finished.
    var onChange: (() -> Void)?

    let summary = NSTextField(labelWithString: "")
    let setAllButton = NSButton(title: "Set Arkiv as Default for All Formats", target: nil, action: nil)
    let result = SettingsForm.note("", width: SettingsForm.cardWidth - 8)
    /// One button and one status line per `DefaultAppFormat.all` entry, in order.
    private(set) var formatButtons: [NSButton] = []
    private(set) var formatDetails: [NSTextField] = []
    /// The running change; tests wait for it.
    private(set) var change: Task<Void, Never>?

    static let footnote = """
        Finder draws a file with its default app’s icon, so Arkiv’s icons appear only for formats that open in Arkiv. Finder can take a while to redraw icons after a change; Arkiv never restarts Finder or clears its caches.

        Finder sees only the last part of a name: .tar.gz shows the GZIP icon in Finder and the TAR.GZ icon inside Arkiv.

        To use another app again, select a file in Finder, choose File → Get Info, pick the app under Open with and click Change All.
        """

    init(apps: DefaultApps, icon: @escaping (DefaultAppFormat) -> NSImage = DefaultAppsPane.documentIcon) {
        self.apps = apps; self.icon = icon
        super.init(frame: .zero)
        setAllButton.target = self; setAllButton.action = #selector(setAll(_:))
        setAllButton.bezelStyle = .rounded
        summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summary.textColor = .secondaryLabelColor
        result.isHidden = true
        let overview = SettingsForm.section(nil, [
            SettingsForm.row("Default archive app", control: setAllButton, detailLabel: summary),
        ], footnote: "Double-clicking an archive opens its default app. Arkiv changes this only when you click a button here, and macOS may ask you to confirm.")
        overview.addArrangedSubview(result)
        let formats = SettingsForm.section("Formats", DefaultAppFormat.all.enumerated().map { makeRow($1, tag: $0) }, footnote: Self.footnote)
        let pane = SettingsForm.scrollingPane([overview, formats])
        addSubview(pane)
        NSLayoutConstraint.activate([
            pane.leadingAnchor.constraint(equalTo: leadingAnchor), pane.trailingAnchor.constraint(equalTo: trailingAnchor),
            pane.topAnchor.constraint(equalTo: topAnchor), pane.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    static func documentIcon(_ format: DefaultAppFormat) -> NSImage {
        let type = UTType(importedAs: format.declaredTypes[0])
        return BundledDocumentIcons.shared.icon(for: type) ?? NSWorkspace.shared.icon(for: type)
    }

    private func makeRow(_ format: DefaultAppFormat, tag: Int) -> NSView {
        // Shared document icons are never resized; size a copy.
        let image = icon(format).copy() as? NSImage ?? NSImage()
        image.size = NSSize(width: 28, height: 28)
        let badge = NSImageView(image: image)
        badge.setAccessibilityElement(false)
        let button = NSButton(title: "Set as Default", target: self, action: #selector(setOne(_:)))
        button.bezelStyle = .rounded; button.tag = tag
        // "Default" replaces the title without moving the column.
        button.widthAnchor.constraint(equalToConstant: ceil(button.fittingSize.width)).isActive = true
        let detail = SettingsForm.note("")
        formatButtons.append(button); formatDetails.append(detail)
        return SettingsForm.row(format.name + "  " + format.endings.joined(separator: "  "), control: button, detailLabel: detail, leading: badge)
    }

    var isChanging: Bool { change != nil }

    func refresh() {
        let statuses = apps.statuses()
        summary.stringValue = DefaultApps.summary(statuses)
        for (index, status) in statuses.enumerated() {
            let button = formatButtons[index], detail = formatDetails[index]
            detail.stringValue = [status.summary, status.iconNote].compactMap { $0 }.joined(separator: ". ")
            detail.textColor = status.isDefault ? ArkivStyle.success : .secondaryLabelColor
            button.title = status.isDefault ? "Default" : "Set as Default"
            button.isEnabled = !status.isDefault && !isChanging
            button.setAccessibilityLabel(status.isDefault ? "Arkiv is the default for \(status.format.name)" : "Set Arkiv as default for \(status.format.name)")
        }
        setAllButton.isEnabled = !isChanging && statuses.contains { !$0.isDefault }
    }

    @objc func setAll(_ sender: Any?) { makeDefault(DefaultAppFormat.all) }
    @objc func setOne(_ sender: NSButton) {
        guard DefaultAppFormat.all.indices.contains(sender.tag) else { return }
        makeDefault([DefaultAppFormat.all[sender.tag]])
    }

    private func makeDefault(_ formats: [DefaultAppFormat]) {
        guard !isChanging else { return }
        if let problem = apps.locationProblem { return show(problem, failed: true) }
        let wanted = formats.filter { !apps.status($0).isDefault }
        show("Changing the default app…", failed: false)
        change = Task { @MainActor [self] in
            var outcomes: [DefaultApps.Outcome] = []
            // One at a time: each may show its own macOS confirmation.
            for format in wanted { outcomes.append(await apps.makeDefault(format)); refresh() }
            change = nil
            refresh()
            let (text, failed) = Self.message(outcomes)
            show(text, failed: failed)
            onChange?()
        }
        refresh()
    }

    static func message(_ outcomes: [DefaultApps.Outcome]) -> (text: String, failed: Bool) {
        let failures = outcomes.filter { $0.problem != nil }
        let done = outcomes.filter { $0.problem == nil }.map(\.status.format.name)
        var lines: [String] = []
        if !done.isEmpty { lines.append("Arkiv now opens \(ListFormatter.localizedString(byJoining: done)).") }
        if !failures.isEmpty {
            for outcome in failures {
                // `.zst` can have changed while `.tzst` did not.
                let extent = outcome.status.handlers.contains(where: \.isArkiv) ? "only partly changed" : "not changed"
                lines.append("\(outcome.status.format.name) was \(extent). \(outcome.status.summary). \(outcome.problem ?? String())")
            }
            lines.append("You can also use Get Info in Finder, as described below.")
        }
        return (lines.isEmpty ? "Arkiv already opens every selected format." : lines.joined(separator: "\n"), !failures.isEmpty)
    }

    private func show(_ text: String, failed: Bool) {
        result.stringValue = text
        result.textColor = failed ? .systemRed : .secondaryLabelColor
        result.isHidden = false
        NSAccessibility.post(element: window ?? self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
