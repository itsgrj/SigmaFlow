import SwiftUI

/// A small silver pill with liquid metal moving through it: the version waiting to go in,
/// at the foot of the sidebar ("1.3.4 is ready", docs/mockups/app-updates.html 02; Gokul
/// picked libraries.dev's Metal badge in silver for it on 30 Nov 2026). It is the one moving
/// surface in SigmaFlow, on purpose: the eye goes to it because nothing else moves.
///
/// Ported from libraries.dev's MetalFxKit `MetalBadge` (MIT, Copyright (c) 2026 Jakub
/// Antalik, github.com/Jakubantalik/Libraries.dev at 4eb9191): the same layers, the silver
/// preset on the dark theme, without the reflections, tilt and pointer bend. The material
/// is drawn by `mfxLiquidMetal` in Shaders/LiquidMetal.metal (a port of Paper Shaders'
/// `liquidMetal`, Apache 2.0), which the Makefile compiles into
/// Contents/Resources/LiquidMetal.metallib. Without that file (a bare `swift build`, or a
/// Mac with no Metal Toolchain when it was built) the badge is the same pill, still white.
struct SilverBadge: View {
    let text: String

    @Environment(\.displayScale) private var displayScale
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var size = CGSize(width: DS.Control.badgeHeight * 2, height: DS.Control.badgeHeight)

    var body: some View {
        let k = DS.Control.badgeScale
        let shape = Capsule(style: .circular)
        ZStack {
            shape.fill(DS.Color.badgeWhite)
            if let library = LiquidMetal.library {
                TimelineView(.animation(minimumInterval: DS.Motion.badgeFrame, paused: reduceMotion || !appearsActive)) { context in
                    shape.fill(DS.Color.badgeWhite)
                        .colorEffect(LiquidMetal.silver.shader(
                            in: library, size: size,
                            time: LiquidMetal.seconds(context.date), ditherScale: displayScale))
                }
            }
            core
            // The inner glow, twice, as the original draws it.
            ForEach(0..<2, id: \.self) { _ in
                shape.stroke(DS.Color.badgeGlow, lineWidth: DS.Control.badgeGlowWidth * 2 * k)
                    .blur(radius: DS.Control.badgeGlowWidth * 0.5 * k)
                    .mask(shape)
            }
            shape.strokeBorder(DS.Color.badgeHairline, lineWidth: DS.Control.badgeHairline * k)
            topRim(shape, offset: DS.Control.badgeHairline * k)
            Text(text)
                .font(DS.Font.data)
                .foregroundStyle(DS.Color.badgeInk)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, DS.Control.badgePadX)
        }
        .frame(height: DS.Control.badgeHeight)
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .accessibilityElement(children: .combine)
    }

    /// A clean white core under the label, so the metal lives at the rim: an ellipse
    /// `coreSize` of the box, solid to `coreSolid` of its radius, fading out by its edge.
    private var core: some View {
        let rx = size.width * LiquidMetal.coreSize, ry = size.height * LiquidMetal.coreSize
        return Circle()
            .fill(RadialGradient(
                stops: [.init(color: DS.Color.badgeWhite, location: LiquidMetal.coreSolid),
                        .init(color: .clear, location: 1)],
                center: .center, startRadius: 0, endRadius: rx))
            .frame(width: rx * 2, height: rx * 2)
            .scaleEffect(x: 1, y: ry / max(rx, 1))
            .opacity(LiquidMetal.coreOpacity)
            .frame(width: size.width, height: size.height)
            .mask(Capsule(style: .circular))
    }

    /// The lit top edge: the pill minus itself moved down a hairline, kept inside the pill.
    private func topRim(_ shape: Capsule, offset: CGFloat) -> some View {
        ZStack {
            shape.fill(DS.Color.badgeRim)
            shape.fill(DS.Color.badgeWhite).offset(y: offset).blendMode(.destinationOut)
        }
        .compositingGroup()
        .mask(shape)
        .allowsHitTesting(false)
    }
}

/// Paper Shaders' `liquidMetal` parameters as libraries.dev's silver preset sets them on a
/// dark background (MetalFxKit `MetalMaterial.preset(.silver, theme: .dark)`), and the
/// window of its material sheet a badge shows (`MetalSheetMapping`). Shader inputs, not
/// look-and-feel tokens: change them only against the original.
struct LiquidMetal {
    var colorBack: SIMD4<Float> = .zero
    var colorTint: SIMD4<Float>
    var speed: Float = 1
    var repetition: Float = 1.5
    var softness: Float = 0.05
    var shiftRed: Float = 0.3
    var shiftBlue: Float = 0.3
    var distortion: Float = 0.1
    var contour: Float = 0.4
    var angle: Float = 90
    /// Preset opacity times the badge's own metal opacity (0.8).
    var opacity: Float

    static let silver = LiquidMetal(colorTint: SIMD4<Float>(1, 1, 1, 0x66 / 255), opacity: 0.88 * 0.8)

    /// The badge's core: an ellipse 49% of the box, solid to 46% of its radius, at 94%.
    static let coreSize: CGFloat = 0.49
    static let coreSolid: CGFloat = 0.46
    static let coreOpacity: Double = 0.94

    /// How much of the web's 140 by 40 sheet a badge samples, divided by this.
    private static let shaderScale: Float = 1.6
    private static let sheetWidth: Float = 140
    private static let sheetHeight: Float = 40

    /// The compiled shader, or nil when the app was built without it.
    static let library: ShaderLibrary? = Bundle.main
        .url(forResource: "LiquidMetal", withExtension: "metallib")
        .map { ShaderLibrary(url: $0) }

    /// One clock for every badge, so two on screen would show the same frame.
    private static let start = Date()
    static func seconds(_ date: Date) -> Double { date.timeIntervalSince(start) }

    func shader(in library: ShaderLibrary, size: CGSize, time: Double, ditherScale: CGFloat) -> Shader {
        let w = max(1, Float(size.width)), h = max(1, Float(size.height))
        let fx = min(1, w / (Self.sheetWidth * Self.shaderScale))
        let fy = min(1, h / (Self.sheetHeight * Self.shaderScale))
        let scale = SIMD2<Float>(fx / w, fy / h)
        let origin = SIMD2<Float>(0.5 - 0.5 * fx, 0.5 - 0.5 * fy)
        return library.mfxLiquidMetal(
            .float2(Double(origin.x), Double(origin.y)),
            .float2(Double(scale.x), Double(scale.y)),
            .float(time * Double(speed)),
            .float4(Double(colorBack.x), Double(colorBack.y), Double(colorBack.z), Double(colorBack.w)),
            .float4(Double(colorTint.x), Double(colorTint.y), Double(colorTint.z), Double(colorTint.w)),
            .float(Double(repetition)), .float(Double(softness)),
            .float(Double(shiftRed)), .float(Double(shiftBlue)),
            .float(Double(distortion)), .float(Double(contour)), .float(Double(angle)),
            .float(Double(opacity)), .float(Double(ditherScale))
        )
    }
}
