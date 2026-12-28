import SwiftUI

/// The iPhone's tokens. Same names and values as the Mac's `DS`
/// (Sources/SigmaFlow/UI/DesignSystem.swift) wherever the Mac has one; the phone-only sizes
/// come from Paper Explorations, "iPhone app, version 1: meetings, 1A 2A 3B 4A picked".
/// Views take no literal values: add a token here instead.
enum DS {
    enum Color {
        static let bg100 = swatch(0x0A0A0A)
        static let gray300 = swatch(0x292929)
        static let gray700 = swatch(0x8F8F8F)
        static let gray900 = swatch(0xA1A1A1)
        static let gray1000 = swatch(0xEDEDED)

        static let border = SwiftUI.Color.white.opacity(0.145)
        static let controlFill = SwiftUI.Color.white.opacity(0.06)
        static let selectedFill = SwiftUI.Color.white.opacity(0.10)
        static let glass = SwiftUI.Color(.sRGB, red: 10 / 255, green: 10 / 255, blue: 10 / 255, opacity: 0.72)
        static let paintingScrim = SwiftUI.Color.black.opacity(0.58)
        static let gaugeOff = SwiftUI.Color.white.opacity(0.14)

        static let ink = gray1000
        static let inkSecondary = gray900
        static let dim = gray700
        static let inkOnInverted = bg100

        /// The recording dot is white, never red (the Mac's `record`).
        static let record = gray1000
        static let meterGreen = swatch(0x32D74B)
        static let meterOff = SwiftUI.Color.white.opacity(0.18)

        private static func swatch(_ hex: UInt32) -> SwiftUI.Color {
            SwiftUI.Color(
                .sRGB,
                red: Double((hex >> 16) & 0xFF) / 255,
                green: Double((hex >> 8) & 0xFF) / 255,
                blue: Double(hex & 0xFF) / 255)
        }
    }

    enum Font {
        static let pixel = "GeistPixel-Square"
        private static let monoFace = "GeistMono-Regular"
        /// Geist Pixel's widest digit; see `SteadyNumber`.
        static let widestDigit: Character = "4"

        /// The page title, "Meetings", and the recording timer.
        static let pageTitle = pixelFont(30)
        static let eyebrow = pixelFont(12)
        static let eyebrowTracking: CGFloat = 0.72
        static let body = pixelFont(14)
        static let caption = pixelFont(13)
        static let rowTitleLarge = pixelFont(16)
        /// The times beside live lines.
        static let mono = SwiftUI.Font.custom(monoFace, size: 12)

        private static func pixelFont(_ size: CGFloat) -> SwiftUI.Font { .custom(pixel, size: size) }
    }

    enum Space {
        static let hair: CGFloat = 2
        static let tight: CGFloat = 4
        static let snug: CGFloat = 8
        static let base: CGFloat = 12
        static let roomy: CGFloat = 16
        static let wide: CGFloat = 20
        /// Between the times column and a live line's words.
        static let lineGap: CGFloat = 14
        /// Between live lines.
        static let linesGap: CGFloat = 18
        /// Between Pause and Stop.
        static let controlsGap: CGFloat = 40
        static let rowPadX: CGFloat = 16
        static let rowPadY: CGFloat = 14
        static let pageSide: CGFloat = 16
        /// The header's own inset beyond the page side.
        static let headerInset: CGFloat = 4
    }

    enum Radius {
        static let chip: CGFloat = 4
        static let control: CGFloat = 6
        /// The list card and the lines card.
        static let card: CGFloat = 14
    }

    enum Size {
        static let roundButton: CGFloat = 40
        static let icon: CGFloat = 16
        static let controlIcon: CGFloat = 20
        static let recordButton: CGFloat = 76
        static let recordDot: CGFloat = 58
        static let recordRing: CGFloat = 3
        static let stopSquare: CGFloat = 28
        static let pauseButton: CGFloat = 56
        static let recDot: CGFloat = 8
        static let meterDot: CGFloat = 5
        static let meterGap: CGFloat = 3
        static let meterDots = 6
        static let lengthColumn: CGFloat = 52
        static let timeColumn: CGFloat = 40
        static let progressWidth: CGFloat = 120
        static let progressHeight: CGFloat = 2
        static let lineHeight: CGFloat = 22
    }

    enum Motion {
        /// How often the timer and the meter redraw while recording.
        static let meterTick: Double = 0.1
    }
}

/// A number that changes while it shows, in a box that doesn't: Geist Pixel has no tabular
/// figures, so each tick would resize the text and push its neighbours (the Mac's
/// `SteadyNumber`, 10 Dec 2026).
struct SteadyNumber: View {
    let text: String
    let font: Font
    var alignment: Alignment = .leading

    var body: some View {
        Text(String(text.map { $0.isNumber ? DS.Font.widestDigit : $0 }))
            .font(font)
            .hidden()
            .overlay(alignment: alignment) { Text(text).font(font).fixedSize() }
            .fixedSize()
    }
}

/// IBM Carbon icons from the asset catalog, tinted with the surrounding foreground colour.
struct CarbonIcon: View {
    let name: String
    var size: CGFloat = DS.Size.icon

    var body: some View {
        Image(name)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }
}

/// The Death of Socrates under the scrim, behind every screen, as on the Mac.
struct Painting: View {
    var body: some View {
        // On a clear base, so the picture fills the screen without making it wider.
        Color.clear
            .overlay {
                if let image = UIImage(named: "background-colour.jpg") {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .overlay(DS.Color.paintingScrim)
            .clipped()
            .ignoresSafeArea()
    }
}

/// A glass surface: the list card, the lines card, the round buttons.
extension View {
    func glass(radius: CGFloat) -> some View {
        background(DS.Color.glass, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(DS.Color.border))
    }
}
