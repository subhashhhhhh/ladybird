/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import SwiftUI

// Spinne's own design language (LAD-65): ink on lilac paper for light surfaces, each Space's colour for the sidebar, and
// threads where things hang together. In Dark the paper is deep ink and the ink is pale, so every surface drawn with these
// follows Spinne's Light or Dark (LAD-69) without knowing of it.
// Inside a browser window the lilac takes the hue of the window's Space (see SpinneTone), so that a page of ours belongs
// to the frame around it: these colours are told the tone by the environment they are drawn in, without knowing of it.
enum Spinne {
    // The main text, and the two quieter steps under it.
    static let ink = SpinneColor(light: 0x1E1546, dark: 0xF2EFFC)
    static let ink2 = SpinneColor(light: 0x4A4170, dark: 0xC6BFE0)
    static let ink3 = SpinneColor(light: 0x5E5582, dark: 0xA49CC6)
    // What white text sits on: the chosen row, the main button.
    static let brand = SpinneColor(light: 0x2B1D63, dark: 0x6F59D6)
    // The brand as text or a mark on a surface.
    static let brandInk = SpinneColor(light: 0x2B1D63, dark: 0xB9A8EE)
    // The ground of a window, the lighter ground beside it, and the cards on them.
    static let paper = SpinneColor(light: 0xEEE8FA, dark: 0x171330)
    static let paper2 = SpinneColor(light: 0xF5F2FC, dark: 0x1D1839)
    static let surface = SpinneColor(light: 0xFFFFFF, dark: 0x272147)
    // A hairline between rows and around cards.
    static let rule = SpinneColor(light: 0xDED6F1, dark: 0x3A3360)
    // A quiet fill: a hovered or chosen row, the trough of a segmented choice, and the chip chosen in it.
    static let tint = SpinneColor(light: 0xE6DEFA, dark: 0x352E5E)
    static let chip = SpinneColor(light: 0xFFFFFF, dark: 0x4B4284)
    static let mark = SpinneColor(light: 0xB9A8EE, dark: 0x8E7AE0)
    // What a destructive action is written in.
    static let danger = SpinneColor(light: 0xB3261F, dark: 0xFF8A80, followsTone: false)

    // On the sidebar's colour: the chip of the tab shown, white in Light and a pale glass in Dark, and what is written on it.
    static let sidebarChip = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.17) : .white
    })
    static let inkOnChip = dynamic(light: 0x1E1546, dark: 0xFFFFFF)

    // The ink and paper that never change, for what is drawn as a picture of a light page (the welcome, the card to keep).
    static let fixedInk = Color(hex: 0x1E1546)
    static let fixedPaper = Color(hex: 0xEEE8FA)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

// One of Spinne's colours: its Light and its Dark, in the tone of where it is drawn.
struct SpinneColor: ShapeStyle, View {
    let light: UInt32
    let dark: UInt32
    var alpha: Double = 1
    // Not for what a colour means by itself, as the red of a warning.
    var followsTone = true

    // For where one of Spinne's colours or none, or white, is chosen between.
    static let clear = SpinneColor(light: 0, dark: 0, alpha: 0, followsTone: false)
    static let white = SpinneColor(light: 0xFFFFFF, dark: 0xFFFFFF, followsTone: false)

    func color(dark isDark: Bool, tone: SpinneTone?) -> Color {
        let hex = isDark ? dark : light
        return ((followsTone ? tone : nil)?.toned(hex) ?? Color(hex: hex)).opacity(alpha)
    }

    func resolve(in environment: EnvironmentValues) -> Color {
        color(dark: environment.colorScheme == .dark, tone: environment.spinneTone)
    }

    func opacity(_ opacity: Double) -> SpinneColor {
        SpinneColor(light: light, dark: dark, alpha: alpha * opacity, followsTone: followsTone)
    }

    // Spinne's own lilac, whatever the tone around: for AppKit, and for what must be a Color.
    var untoned: Color {
        let light = light, dark = dark, alpha = alpha
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light).withAlphaComponent(alpha)
        })
    }

    var body: some View {
        Rectangle().fill(self)
    }
}

// The hue Spinne's colours take in a window: its Space's, and as much of it as the Space's colour has. Each colour keeps
// its own lightness, so what reads on lilac reads the same in any tone.
struct SpinneTone: Equatable {
    // The hue as an angle in Oklab, in radians, and how colourful against Spinne's own lilac: 0 is grey, 1 is as lilac is.
    var hue: Double
    var strength: Double

    init(_ color: ThemeColor) {
        let lab = Self.oklab(red: color.red, green: color.green, blue: color.blue)
        hue = atan2(lab.b, lab.a)
        // NB: A Space's colour is deep and full (Forest's chroma is about 0.08); one half as colourful tones half as much.
        strength = min(1, (lab.a * lab.a + lab.b * lab.b).squareRoot() / 0.07)
    }

    func toned(_ hex: UInt32) -> Color {
        let lab = Self.oklab(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
        var chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot() * strength
        // The most colourful this lightness can be in this hue on a display, if that is less.
        var rgb = Self.srgb(lightness: lab.l, a: chroma * cos(hue), b: chroma * sin(hue))
        var steps = 0
        while steps < 24, !rgb.allSatisfy({ $0 >= -0.0005 && $0 <= 1.0005 }) {
            chroma *= 0.92
            rgb = Self.srgb(lightness: lab.l, a: chroma * cos(hue), b: chroma * sin(hue))
            steps += 1
        }
        return Color(red: min(max(rgb[0], 0), 1), green: min(max(rgb[1], 0), 1), blue: min(max(rgb[2], 0), 1))
    }

    private static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ value: Double) -> Double {
        value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    // Oklab (Björn Ottosson, 2020) from sRGB and back.
    private static func oklab(red: Double, green: Double, blue: Double) -> (l: Double, a: Double, b: Double) {
        let r = linear(red), g = linear(green), b = linear(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    private static func srgb(lightness: Double, a: Double, b: Double) -> [Double] {
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        let red = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let green = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let blue = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        // NB: Kept unclamped while linear, so that the caller sees what is out of the display's range.
        return [red, green, blue].map { $0 < 0 ? $0 : ($0 > 1 ? $0 : encoded($0)) }
    }
}

private struct SpinneToneKey: EnvironmentKey {
    static let defaultValue: SpinneTone? = nil
}

extension EnvironmentValues {
    // The tone Spinne's colours are drawn in here, or nil for Spinne's own lilac.
    var spinneTone: SpinneTone? {
        get { self[SpinneToneKey.self] }
        set { self[SpinneToneKey.self] = newValue }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// A button on the sidebar's colour: it lights up under the pointer, and more while pressed, as Zen's and Ardia's do.
struct SidebarButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 7

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, cornerRadius: cornerRadius)
    }

    private struct Face: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .background(.white.opacity(!isEnabled ? 0 : (configuration.isPressed ? 0.22 : (isHovered ? 0.12 : 0))),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
    }
}

// The thread a folder's tabs hang on, beside one row: it comes down from the row above, ties a knot at this row's middle,
// and goes on down unless this is the folder's last tab.
struct FolderThread: View {
    let isLast: Bool

    var body: some View {
        GeometryReader { proxy in
            let x = proxy.size.width / 2
            let mid = proxy.size.height / 2
            Path { path in
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: isLast ? mid : proxy.size.height))
            }
            .stroke(.white.opacity(0.45), lineWidth: 1.2)
            Circle()
                .fill(.white.opacity(0.85))
                .frame(width: 4.5, height: 4.5)
                .position(x: x, y: mid)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
