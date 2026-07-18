import AppKit

@MainActor
enum ProviderBrand {
    static func icon(for providerName: String, pointSize: CGFloat) -> NSImage? {
        let isClaude = providerName.hasPrefix("Claude")
        let resource = isClaude ? "ClaudeSpark" : "OpenAIBlossom"
        // Do not use SwiftPM's generated `Bundle.module` accessor in the
        // installed app: its fallback contains the absolute build path on the
        // external project drive. Resolve the bundle copied into the app's
        // Resources directory so macOS never asks for removable-volume access.
        guard let resources = Bundle.main.resourceURL,
              let resourceBundle = Bundle(
                  url: resources.appendingPathComponent("AIUsage_AIUsage.bundle", isDirectory: true)
              ),
              let url = resourceBundle.url(forResource: resource, withExtension: "svg"),
              let source = NSImage(contentsOf: url),
              let image = source.copy() as? NSImage else { return nil }

        image.size = NSSize(width: pointSize, height: pointSize)
        // OpenAI's mark is specified as monochrome and should follow system tint.
        // Claude's official clay Spark remains in its supplied brand color.
        image.isTemplate = !isClaude
        return image
    }
}
