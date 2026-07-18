import AppKit

@MainActor
final class ProviderHeaderView: NSView {
    static let preferredWidth: CGFloat = 430
    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")

    init(snapshot: ProviderSnapshot) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.preferredWidth, height: 36))

        if let icon = ProviderBrand.icon(for: snapshot.name, pointSize: 17) {
            iconView.image = icon
            iconView.imageScaling = .scaleProportionallyDown
            iconView.frame = NSRect(x: 16, y: 9, width: 18, height: 18)
            addSubview(iconView)
        } else {
            let glyph = NSTextField(labelWithString: snapshot.name.hasPrefix("Claude") ? "✳" : "⬡")
            glyph.font = .systemFont(ofSize: 17)
            glyph.alignment = .center
            glyph.frame = NSRect(x: 14, y: 7, width: 22, height: 22)
            addSubview(glyph)
        }

        let plan = snapshot.planLabel.map { " — \($0)" } ?? ""
        titleField.stringValue = snapshot.name + plan
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.frame = NSRect(x: 43, y: 8, width: 370, height: 20)
        addSubview(titleField)

        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(titleField.stringValue)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

@MainActor
final class UsageRowView: NSView {
    private let limitWindow: LimitWindow
    private let titleField = NSTextField(labelWithString: "")
    private let detailField = NSTextField(labelWithString: "")
    private let percentField = NSTextField(labelWithString: "")
    private let track = NSView()
    private let fill = NSView()

    init(window: LimitWindow) {
        self.limitWindow = window
        super.init(frame: NSRect(x: 0, y: 0, width: ProviderHeaderView.preferredWidth, height: 52))

        titleField.stringValue = window.label
        titleField.font = .systemFont(ofSize: 12, weight: .medium)
        titleField.textColor = .labelColor
        titleField.lineBreakMode = .byTruncatingTail
        titleField.frame = NSRect(x: 16, y: 28, width: 134, height: 17)
        addSubview(titleField)

        detailField.stringValue = window.detail ?? resetText(window.resetsAt)
        detailField.font = .systemFont(ofSize: 10, weight: .regular)
        detailField.textColor = .secondaryLabelColor
        detailField.lineBreakMode = .byClipping
        // The detail occupies its own line, so let it use the full row width.
        // Previously it inherited the title column's 134pt width and clipped
        // reset descriptions such as "in 6d 21h".
        detailField.frame = NSRect(x: 16, y: 7, width: 398, height: 15)
        addSubview(detailField)

        track.wantsLayer = true
        track.frame = NSRect(x: 158, y: 22, width: 190, height: 7)
        track.layer?.cornerRadius = 3.5
        addSubview(track)

        fill.wantsLayer = true
        fill.frame = NSRect(x: 0, y: 0, width: fillWidth, height: 7)
        fill.layer?.cornerRadius = 3.5
        track.addSubview(fill)

        percentField.stringValue = window.isReported ? "\(UsageFormatter.roundedPercent(window.percent))%" : "—"
        percentField.alignment = .right
        percentField.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        percentField.frame = NSRect(x: 356, y: 17, width: 58, height: 18)
        addSubview(percentField)

        updateColors()
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(window.label)
        let usageValue = window.isReported
            ? "\(UsageFormatter.roundedPercent(window.percent)) percent used"
            : "Usage not reported"
        setAccessibilityValue("\(usageValue). \(detailField.stringValue)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private var fillWidth: CGFloat {
        190 * CGFloat(min(max(limitWindow.percent, 0), 100) / 100)
    }

    private func updateColors() {
        let color = limitWindow.isReported
            ? UsageFormatter.severityColor(limitWindow.percent)
            : NSColor.secondaryLabelColor
        fill.layer?.backgroundColor = color.cgColor
        percentField.textColor = color
        track.layer?.backgroundColor = NSColor.tertiaryLabelColor.withAlphaComponent(0.22).cgColor
    }

    private func resetText(_ date: Date?) -> String {
        guard let description = UsageFormatter.resetDescription(date) else { return "Reset time unavailable" }
        return description.prefix(1).uppercased() + String(description.dropFirst())
    }
}
