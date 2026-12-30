import SwiftUI
import AppKit
import CoreText

// MARK: - Convx Typography & Bundled Font Registration

public enum ConvxResourceBundle {
    public static func url(forResource name: String, withExtension ext: String?, subdirectory: String? = nil) -> URL? {
        if let u = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdirectory) {
            return u
        }
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("Convx_Convx.bundle"),
           let nested = Bundle(url: resURL),
           let u = nested.url(forResource: name, withExtension: ext, subdirectory: subdirectory) {
            return u
        }
        if !Bundle.main.bundlePath.hasSuffix(".app") {
            return Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subdirectory)
        }
        return nil
    }
}

public enum ConvxFonts {
    private static var registered = false

    public static func registerBundledFonts() {
        guard !registered else { return }
        registered = true
        let fontFiles = [
            "chillax_regular.otf",
            "chillax_medium.otf",
            "chillax_semibold.otf",
            "chillax_bold.otf",
            "outfit.ttf",
            "plus_jakarta_sans.ttf",
            "google_sans_flex.ttf"
        ]
        for file in fontFiles {
            if let url = ConvxResourceBundle.url(forResource: file, withExtension: nil, subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }

    public static func font(
        _ choice: ConvxFontChoice,
        size: CGFloat,
        weight: Font.Weight = .regular
    ) -> Font {
        switch choice {
        case .system:
            return .system(size: size, weight: weight, design: .default)
        case .chillax:
            let name: String
            switch weight {
            case .bold, .heavy, .black: name = "Chillax-Bold"
            case .semibold: name = "Chillax-Semibold"
            case .medium: name = "Chillax-Medium"
            default: name = "Chillax-Regular"
            }
            return .custom(name, size: size)
        case .outfit:
            return .custom("Outfit", size: size).weight(weight)
        case .plusJakarta:
            return .custom("Plus Jakarta Sans", size: size).weight(weight)
        case .googleSans:
            return .custom("Google Sans Flex", size: size).weight(weight)
        }
    }

    public static func wordmarkFont(size: CGFloat, useChillax: Bool) -> Font {
        if useChillax {
            return .custom("Chillax-Bold", size: size)
        }
        return .system(size: size, weight: .bold, design: .rounded)
    }
}

// MARK: - Convx Design Tokens & Adaptive Liquid Glass Modifiers

public enum ConvxColors {
    public static let appleMusicRed = Color(red: 0.980, green: 0.176, blue: 0.282) // #FA2D48
    public static let convxBlue = Color(red: 0.322, green: 0.408, blue: 0.847) // #5268D8
}

public struct LiquidGlassSurfaceModifier<S: Shape>: ViewModifier {
    let shape: S
    let style: LiquidGlassStyle
    let interactive: Bool
    let tint: Color?

    public func body(content: Content) -> some View {
        switch style {
        case .clear:
            if interactive {
                if let tint {
                    content.glassEffect(.regular.tint(tint.opacity(0.18)).interactive(), in: shape)
                } else {
                    content.glassEffect(.regular.interactive(), in: shape)
                }
            } else {
                if let tint {
                    content.glassEffect(.regular.tint(tint.opacity(0.16)), in: shape)
                } else {
                    content.glassEffect(.regular, in: shape)
                }
            }
        case .tinted:
            let baseTint = (tint ?? Color.primary).opacity(0.22)
            if interactive {
                content.glassEffect(.regular.tint(baseTint).interactive(), in: shape)
            } else {
                content.glassEffect(.regular.tint(baseTint), in: shape)
            }
        case .classic:
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        }
    }
}

public extension View {
    func convxGlass<S: Shape>(
        in shape: S,
        style: LiquidGlassStyle = .clear,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(LiquidGlassSurfaceModifier(shape: shape, style: style, interactive: interactive, tint: tint))
    }
}

// MARK: - Artwork Color Palette Extractor (Ported from Convx MeshGradientBackground.kt)

public struct ArtworkPalette: Equatable, Sendable {
    public let primary: Color
    public let secondary: Color
    public let tertiary: Color
    public let quaternary: Color
    public let accent: Color

    public static let fallback = ArtworkPalette(
        primary: Color(red: 0.16, green: 0.11, blue: 0.18),
        secondary: Color(red: 0.28, green: 0.10, blue: 0.16),
        tertiary: Color(red: 0.10, green: 0.14, blue: 0.24),
        quaternary: Color(red: 0.08, green: 0.08, blue: 0.11),
        accent: ConvxColors.appleMusicRed
    )

    public var meshColors: [Color] {
        [primary, secondary, tertiary, quaternary]
    }
}

public actor ArtworkColorExtractor {
    public static let shared = ArtworkColorExtractor()
    private var cache: [String: ArtworkPalette] = [:]

    public func palette(for image: NSImage, key: String) -> ArtworkPalette {
        if let hit = cache[key] { return hit }
        let extracted = Self.extract(from: image)
        if cache.count > 96 { cache.removeAll() }
        cache[key] = extracted
        return extracted
    }

    private static func extract(from image: NSImage) -> ArtworkPalette {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .fallback
        }
        let size = 32
        let bytesPerPixel = 4
        let bytesPerRow = size * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: size * size * bytesPerPixel)
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return .fallback
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        // Sample 4 quadrants + find most vibrant swatch for accent (Convx style)
        struct RGB { var r: Double; var g: Double; var b: Double; var count: Double }
        var quadrants = [
            RGB(r: 0, g: 0, b: 0, count: 0),
            RGB(r: 0, g: 0, b: 0, count: 0),
            RGB(r: 0, g: 0, b: 0, count: 0),
            RGB(r: 0, g: 0, b: 0, count: 0)
        ]
        var bestAccentScore = -1.0
        var bestAccent: (Double, Double, Double) = (0.98, 0.18, 0.28)

        for y in 0..<size {
            for x in 0..<size {
                let idx = (y * size + x) * 4
                let r = Double(pixels[idx]) / 255.0
                let g = Double(pixels[idx + 1]) / 255.0
                let b = Double(pixels[idx + 2]) / 255.0
                let q = (y >= size / 2 ? 2 : 0) + (x >= size / 2 ? 1 : 0)
                quadrants[q].r += r
                quadrants[q].g += g
                quadrants[q].b += b
                quadrants[q].count += 1

                let maxC = max(r, max(g, b))
                let minC = min(r, min(g, b))
                let sat = maxC > 0 ? (maxC - minC) / maxC : 0
                let lum = 0.299 * r + 0.587 * g + 0.114 * b
                if lum > 0.22 && lum < 0.85 {
                    let score = sat * 2.0 - abs(lum - 0.52)
                    if score > bestAccentScore {
                        bestAccentScore = score
                        bestAccent = (r, g, b)
                    }
                }
            }
        }

        func tune(_ rgb: RGB) -> Color {
            guard rgb.count > 0 else { return Color(red: 0.12, green: 0.12, blue: 0.16) }
            let r = rgb.r / rgb.count
            let g = rgb.g / rgb.count
            let b = rgb.b / rgb.count
            let ns = NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
            var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
            ns.usingColorSpace(.sRGB)?.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
            // Boost saturation slightly & clamp brightness like Convx MeshGradientBackground.tuned()
            let tunedSat = min(max(s * 1.25, 0.22), 0.88)
            let tunedBr = min(max(br * 0.82, 0.18), 0.62)
            return Color(hue: Double(h), saturation: Double(tunedSat), brightness: Double(tunedBr))
        }

        let accentColor: Color = {
            if bestAccentScore < 0.2 { return ConvxColors.appleMusicRed }
            let ns = NSColor(srgbRed: bestAccent.0, green: bestAccent.1, blue: bestAccent.2, alpha: 1.0)
            var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
            ns.usingColorSpace(.sRGB)?.getHue(&h, saturation: &s, brightness: &br, alpha: &a)
            return Color(hue: Double(h), saturation: Double(min(max(s, 0.55), 0.92)), brightness: Double(min(max(br, 0.62), 0.95)))
        }()

        return ArtworkPalette(
            primary: tune(quadrants[0]),
            secondary: tune(quadrants[1]),
            tertiary: tune(quadrants[2]),
            quaternary: tune(quadrants[3]),
            accent: accentColor
        )
    }
}
