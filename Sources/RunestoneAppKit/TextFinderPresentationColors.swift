#if canImport(AppKit)
import AppKit

/// Derive borderless result fills from the actual editor theme, including when
/// its brightness differs from the system appearance. Syntax colors cannot
/// guarantee contrast on a result plate, so choose black or white per fill.
struct TextFinderPresentationColors {
    let matchBackground: NSColor
    let matchForeground: NSColor
    static var findIndicatorForeground: NSColor {
        foreground(against: opaqueRGB(.findHighlightColor))
    }

    init(editorBackground: NSColor) {
        let base = Self.opaqueRGB(editorBackground)
        let ink = Self.foreground(against: base)
        matchBackground = base.blended(withFraction: 0.2, of: ink) ?? base
        matchForeground = Self.foreground(against: matchBackground)
    }

    private static func opaqueRGB(_ color: NSColor) -> NSColor {
        let fallback = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? .white
        let rgb = color.usingColorSpace(.sRGB) ?? fallback
        let alpha = min(1, max(0, rgb.alphaComponent))
        return NSColor(srgbRed: min(1, max(0, rgb.redComponent * alpha + fallback.redComponent * (1 - alpha))),
                       green: min(1, max(0, rgb.greenComponent * alpha + fallback.greenComponent * (1 - alpha))),
                       blue: min(1, max(0, rgb.blueComponent * alpha + fallback.blueComponent * (1 - alpha))), alpha: 1)
    }

    private static func foreground(against color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.sRGB) ?? .white
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05) ? .black : .white
    }
}
#endif
