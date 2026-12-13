import AppKit

extension SupportLinks.Mark {
    /// The badge fill: each platform's hue, toned so the white mark keeps at
    /// least 3:1 contrast in both appearances and sits quietly beside the
    /// Settings sidebar badges.
    var accent: NSColor {
        switch self {
        case .githubSponsors: return Self.rose
        case .patreon: return Self.coral
        case .koFi: return Self.sky
        }
    }
    private static let rose = ArkivStyle.dynamic(light: ArkivStyle.srgb(0xBF3989), dark: ArkivStyle.srgb(0xC24A8B))
    private static let coral = ArkivStyle.dynamic(light: ArkivStyle.srgb(0xD24B3C), dark: ArkivStyle.srgb(0xD65A4A))
    private static let sky = ArkivStyle.dynamic(light: ArkivStyle.srgb(0x1B84B8), dark: ArkivStyle.srgb(0x2490C4))

    /// The platform's mark as a template image (tinted by the image view),
    /// drawn with paths at whatever scale it is rendered: crisp at 1× and 2×,
    /// and no raster asset or network request.
    func image(side: CGFloat = SupportPlatformBadge.markSide) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            Self.draw(self, in: rect)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityName
        return image
    }

    var accessibilityName: String {
        switch self {
        case .githubSponsors: return "GitHub Sponsors"
        case .patreon: return "Patreon"
        case .koFi: return "Ko-fi"
        }
    }

    private static func draw(_ mark: Self, in rect: NSRect) {
        NSColor.black.set()
        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> NSRect {
            NSRect(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y, width: rect.width * width, height: rect.height * height)
        }
        switch mark {
        case .githubSponsors:
            // A heart, as on GitHub's Sponsor button.
            heart(in: box(0.02, 0.06, 0.96, 0.9)).fill()
        case .patreon:
            // A disc and an upright bar.
            NSBezierPath(ovalIn: box(0.34, 0.3, 0.62, 0.62)).fill()
            NSBezierPath(roundedRect: box(0.04, 0.06, 0.2, 0.88), xRadius: rect.width * 0.03, yRadius: rect.width * 0.03).fill()
        case .koFi:
            // A cup with a handle and a heart cut out of it.
            NSBezierPath(roundedRect: box(0.02, 0.12, 0.7, 0.68), xRadius: rect.width * 0.14, yRadius: rect.width * 0.14).fill()
            let handle = NSBezierPath(ovalIn: box(0.58, 0.32, 0.3, 0.3))
            handle.lineWidth = rect.width * 0.12
            handle.stroke()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            heart(in: box(0.15, 0.25, 0.44, 0.42)).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// A symmetric heart filling `rect`, point at the bottom.
    static func heart(in rect: NSRect) -> NSBezierPath {
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y) }
        let path = NSBezierPath()
        path.move(to: point(0.5, 0))
        path.curve(to: point(0, 0.64), controlPoint1: point(0.32, 0.16), controlPoint2: point(0, 0.38))
        path.curve(to: point(0.5, 0.8), controlPoint1: point(0, 0.98), controlPoint2: point(0.4, 1.06))
        path.curve(to: point(1, 0.64), controlPoint1: point(0.6, 1.06), controlPoint2: point(1, 0.98))
        path.curve(to: point(0.5, 0), controlPoint1: point(1, 0.38), controlPoint2: point(0.68, 0.16))
        path.close()
        return path
    }
}

/// A 22 pt rounded badge holding a support platform's mark in white, in the
/// same style as the Settings sidebar badges. Decorative: the row's title
/// names the platform for VoiceOver.
final class SupportPlatformBadge: NSView {
    static let side: CGFloat = 22
    static let markSide: CGFloat = 13
    static let radius: CGFloat = 6
    let mark: SupportLinks.Mark
    let markView: NSImageView

    init(mark: SupportLinks.Mark) {
        self.mark = mark
        markView = NSImageView(image: mark.image())
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        translatesAutoresizingMaskIntoConstraints = false
        markView.imageScaling = .scaleNone
        markView.contentTintColor = .white
        markView.translatesAutoresizingMaskIntoConstraints = false
        markView.setAccessibilityElement(false)
        addSubview(markView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.side),
            heightAnchor.constraint(equalToConstant: Self.side),
            markView.centerXAnchor.constraint(equalTo: centerXAnchor),
            markView.centerYAnchor.constraint(equalTo: centerYAnchor),
            markView.widthAnchor.constraint(equalToConstant: Self.markSide),
            markView.heightAnchor.constraint(equalToConstant: Self.markSide),
        ])
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.side, height: Self.side) }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius)
        // Resolved here, so the fill follows the view's appearance.
        let base = mark.accent.usingColorSpace(.sRGB) ?? mark.accent
        if ArkivStyle.prefersPlainSurfaces {
            base.setFill(); shape.fill()
        } else {
            // A soft top highlight, like the sidebar's system badges.
            let top = base.blended(withFraction: 0.18, of: .white) ?? base
            NSGradient(starting: base, ending: top)?.draw(in: shape, angle: 90)
        }
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius - 0.5, yRadius: Self.radius - 0.5)
        edge.lineWidth = 1
        NSColor.black.withAlphaComponent(0.1).setStroke(); edge.stroke()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
