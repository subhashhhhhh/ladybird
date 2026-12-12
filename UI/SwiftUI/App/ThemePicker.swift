/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

// The theme picker of a Space (LAD-63), in the spirit of Zen's: a round canvas where a dot's direction is the hue and
// its distance from the middle how bright it is, with up to two matching colours; presets in pages; a wave slider for
// how strongly the colour shows; and a dial for the texture. Everything shows on the sidebar as it changes.

// The texture over a theme's colours.
enum TextureKind: String, Codable, CaseIterable {
    case none
    case grain
    case sand
    case denim
    case tweed

    var title: String {
        switch self {
        case .none: "None"
        case .grain: "Grain"
        case .sand: "Sand"
        case .denim: "Denim"
        case .tweed: "Tweed"
        }
    }

    // How much of the texture shows at full strength, over the colours.
    var strength: Double {
        switch self {
        case .none: 0
        case .grain: 0.4
        case .sand: 0.22
        case .denim: 0.45
        case .tweed: 0.45
        }
    }

    var next: TextureKind {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    var image: CGImage { Self.images[self] ?? Self.images[.grain]! }

    // A tile of each, made once: grey values about the middle, which the overlay blend lightens and darkens by.
    private static let images: [TextureKind: CGImage] = {
        var result: [TextureKind: CGImage] = [:]
        for kind in TextureKind.allCases where kind != .none {
            result[kind] = makeTile(kind)
        }
        return result
    }()

    private static func makeTile(_ kind: TextureKind) -> CGImage {
        let size = 128
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 128, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let noise = Double.random(in: -1...1, using: &generator)
                var value: Double
                switch kind {
                case .grain:
                    value = 128 + 127 * noise
                case .sand:
                    value = 128 + 45 * noise
                case .denim:
                    // NB: Twill: diagonal ribs, a little uneven.
                    value = 128 + 55 * sin(Double(x + y) * .pi / 2) + 30 * noise
                case .tweed:
                    // NB: A check of short dashes, each way.
                    let across = sin(Double(x) * .pi / 3) * (y % 6 < 3 ? 1 : -1)
                    let down = sin(Double(y) * .pi / 3) * (x % 6 < 3 ? 1 : -1)
                    value = 128 + 35 * across + 35 * down + 35 * noise
                case .none:
                    value = 128
                }
                pixels[y * size + x] = UInt8(max(0, min(255, value)))
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

// How the second and third colours sit around the first on the canvas: the same distance from the middle, at these
// turns of the hue.
enum ThemeHarmony: String, Codable {
    case single
    case complementary
    case neighbour
    case splitComplementary
    case analogous
    case triadic

    var offsets: [Double] {
        switch self {
        case .single: []
        case .complementary: [180]
        case .neighbour: [310]
        case .splitComplementary: [150, 210]
        case .analogous: [50, 310]
        case .triadic: [120, 240]
        }
    }

    // The ways of matching for a number of colours, in the order the picker's third button goes through them.
    static func choices(for count: Int) -> [ThemeHarmony] {
        switch count {
        case 2: [.complementary, .neighbour]
        case 3: [.splitComplementary, .analogous, .triadic]
        default: [.single]
        }
    }
}

// Where the picker's main dot is: its hue in degrees (0 to the right, going clockwise), and its distance from the
// middle, 0 to 1; and how the other colours match it. A grey has no hue: its distance is how light it is.
struct ThemeDot: Codable, Equatable {
    var hue: Double
    var distance: Double
    var harmony: ThemeHarmony = .single
    var isGrey = false

    // The theme's colours, the dot's and its matches'.
    var colors: [ThemeColor] {
        if isGrey {
            return [ThemeColor(distance, distance, distance)]
        }
        return ([0] + harmony.offsets).map { Self.color(hue: hue + $0, distance: distance) }
    }

    // A colour of the canvas: hue from the direction; dark in the middle, the pure hue halfway out, light at the edge.
    static func color(hue: Double, distance: Double) -> ThemeColor {
        let lightness = min(max(distance, 0), 1)
        let saturation = 0.9 + 0.1 * lightness
        return hsl(hue: hue, saturation: saturation, lightness: lightness)
    }

    static func hsl(hue: Double, saturation: Double, lightness: Double) -> ThemeColor {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        let chroma = (1 - abs(2 * lightness - 1)) * saturation
        func channel(_ n: Double) -> Double {
            let k = (n + h * 12).truncatingRemainder(dividingBy: 12)
            return lightness - chroma / 2 * max(-1, min(k - 3, 9 - k, 1))
        }
        return ThemeColor(channel(0), channel(8), channel(4))
    }

    // The dot a colour is at, for a theme made before the picker: its hue, and its lightness as the distance.
    init(_ color: ThemeColor) {
        let maximum = max(color.red, color.green, color.blue), minimum = min(color.red, color.green, color.blue)
        let lightness = (maximum + minimum) / 2
        var hue = 0.0
        if maximum != minimum {
            let delta = maximum - minimum
            if maximum == color.red {
                hue = 60 * ((color.green - color.blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maximum == color.green {
                hue = 60 * ((color.blue - color.red) / delta + 2)
            } else {
                hue = 60 * ((color.red - color.green) / delta + 4)
            }
        }
        self.hue = (hue + 360).truncatingRemainder(dividingBy: 360)
        self.distance = lightness
        self.isGrey = maximum - minimum < 0.04
    }

    init(hue: Double, distance: Double, harmony: ThemeHarmony = .single, isGrey: Bool = false) {
        self.hue = hue
        self.distance = distance
        self.harmony = harmony
        self.isGrey = isGrey
    }
}

// Our own presets (LAD-50: not Zen's nor Arc's): pages of nine, as dots on the canvas. No purple, which is the private
// window's.
enum ThemePickerPresets {
    private static let hues: [Double] = [352, 14, 32, 48, 96, 148, 178, 202, 228]

    static let pages: [[ThemeDot]] = [
        hues.map { ThemeDot(hue: $0, distance: 0.42) },
        hues.map { ThemeDot(hue: $0, distance: 0.4, harmony: .analogous) },
        hues.map { ThemeDot(hue: $0, distance: 0.78) },
        hues.map { ThemeDot(hue: $0, distance: 0.76, harmony: .analogous) },
        hues.map { ThemeDot(hue: $0, distance: 0.24) },
        hues.map { ThemeDot(hue: $0, distance: 0.26, harmony: .splitComplementary) },
        (0..<9).map { ThemeDot(hue: 0, distance: 0.88 - Double($0) * 0.1, isGrey: true) },
    ]
}

// Window-wide light, dark or the system's, which the picker's three buttons set.
enum AppearanceChoice: String, CaseIterable {
    case auto
    case light
    case dark

    private static let key = "SpinneAppearance"

    static var current: AppearanceChoice {
        AppearanceChoice(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .auto
    }

    // NB: The launch applies the choice it finds without saving it: one given as an argument (-SpinneAppearance dark) is
    //     for that launch, and saved it would be every later launch's.
    @MainActor
    func apply(saving: Bool = true) {
        if saving {
            UserDefaults.standard.set(rawValue, forKey: Self.key)
        }
        AppearanceState.shared.choice = self
        // NB: Every window follows the app's appearance, and SwiftUI's colour scheme follows the window's. A window with an
        //     appearance of its own would keep it, so none is left with one.
        switch self {
        case .auto: NSApplication.shared.appearance = nil
        case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        }
        for window in NSApplication.shared.windows where window.appearance != nil {
            window.appearance = nil
        }
        // NB: The pages follow the app's appearance, not the system's, so they're told of it as they are of the system's.
        LBHub.appAppearanceDidChange()
    }

    var symbol: String {
        switch self {
        case .auto: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }

    var title: String {
        switch self {
        case .auto: "Match the System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

// Spinne's choice of appearance, which its windows' colour scheme follows (LAD-69).
@MainActor
@Observable
final class AppearanceState {
    static let shared = AppearanceState()
    var choice = AppearanceChoice.current
}

private func tick() {
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
}

struct ThemePicker: View {
    @Binding var theme: SpaceTheme
    @State private var page = 0
    private var appearance: AppearanceChoice { AppearanceState.shared.choice }
    @State private var isDraggingDot = false

    private var dot: ThemeDot? {
        theme.dot ?? theme.colors.first.map { ThemeDot($0) }
    }

    private var dotCount: Int { dot.map { $0.isGrey ? 1 : $0.harmony.offsets.count + 1 } ?? 0 }

    var body: some View {
        VStack(spacing: 12) {
            canvas
            presetRow
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Strength")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Spinne.ink2)
                    WaveSlider(value: Binding(
                        get: { (theme.intensity - 0.3) / 0.7 },
                        set: { theme.intensity = 0.3 + 0.7 * min(max($0, 0), 1) }))
                        .disabled(dot == nil)
                        .accessibilityIdentifier("theme-strength")
                }
                VStack(spacing: 2) {
                    TextureDial(kind: Binding(get: { theme.textureKind ?? (theme.texture > 0 ? .grain : .none) }, set: { theme.textureKind = $0 }),
                        amount: $theme.texture)
                        .accessibilityIdentifier("theme-texture")
                    Text((theme.textureKind ?? .none) == .none ? "Grain" : (theme.textureKind ?? .grain).title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Spinne.ink2)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(12)
        .frame(width: 364)
        .background(Spinne.surface)
        .foregroundStyle(Spinne.ink)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("theme-picker")
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { proxy in
            let side = proxy.size.width
            let radius = side / 2
            let center = CGPoint(x: radius, y: radius)
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Spinne.paper2)
                WebGrid(inset: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                if dot == nil {
                    Text("Click the web to pick a colour")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Spinne.ink2)
                }
                if let dot, !dot.isGrey {
                    // The threads the smaller drops hang on.
                    Path { path in
                        let main = point(hue: dot.hue, distance: dot.distance, center: center, radius: radius)
                        for offset in dot.harmony.offsets {
                            path.move(to: main)
                            path.addLine(to: point(hue: dot.hue + offset, distance: dot.distance, center: center, radius: radius))
                        }
                    }
                    .stroke(Spinne.ink.opacity(0.45), lineWidth: 1)
                    .accessibilityHidden(true)
                    ForEach(Array(dot.harmony.offsets.enumerated()), id: \.offset) { _, offset in
                        ColorDot(color: ThemeDot.color(hue: dot.hue + offset, distance: dot.distance), size: 16, border: 3)
                            .position(point(hue: dot.hue + offset, distance: dot.distance, center: center, radius: radius))
                    }
                }
                if let dot {
                    ColorDot(color: dot.colors[0], size: 38, border: 6)
                        .scaleEffect(isDraggingDot ? 1.2 : 1)
                        .animation(.spring(duration: 0.4, bounce: 0.3), value: dot)
                        .position(dot.isGrey ? CGPoint(x: radius, y: side * (1 - dot.distance)) : point(hue: dot.hue, distance: dot.distance, center: center, radius: radius))
                        .accessibilityHidden(true)
                }
                VStack {
                    appearanceButtons
                        .padding(.top, 12)
                    Spacer()
                    dotButtons
                        .padding(.bottom, 10)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isDraggingDot = true
                    place(at: value.location, center: center, radius: radius)
                }
                .onEnded { _ in isDraggingDot = false })
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colour")
        .accessibilityValue(dot.map { $0.isGrey ? "grey" : "hue \(Int($0.hue)), brightness \(Int($0.distance * 100))%" } ?? "none")
        .accessibilityAdjustableAction { direction in
            var changed = dot ?? ThemeDot(hue: 0, distance: 0.45)
            changed.hue += direction == .increment ? 15 : -15
            setDot(changed)
        }
        .accessibilityIdentifier("theme-canvas")
    }

    private func point(hue: Double, distance: Double, center: CGPoint, radius: CGFloat) -> CGPoint {
        let radians = hue * .pi / 180
        // NB: Dots stay inside the circle, by their own size.
        let reach = (radius - 22) * min(max(distance, 0), 1)
        return CGPoint(x: center.x + cos(radians) * reach, y: center.y + sin(radians) * reach)
    }

    private func place(at location: CGPoint, center: CGPoint, radius: CGFloat) {
        let dx = location.x - center.x, dy = location.y - center.y
        let reach = radius - 22
        let distance = min(hypot(dx, dy) / reach, 1)
        var hue = atan2(dy, dx) * 180 / .pi
        if hue < 0 { hue += 360 }
        var changed = dot ?? ThemeDot(hue: hue, distance: distance)
        changed.hue = hue
        changed.distance = distance
        changed.isGrey = false
        setDot(changed)
    }

    private func setDot(_ dot: ThemeDot) {
        theme.dot = dot
        theme.colors = dot.colors
        theme.name = SpaceTheme.custom
        // NB: The picker's gradient runs along the window's diagonal, as Zen's does.
        theme.angle = 135
    }

    private var dotButtons: some View {
        HStack(spacing: 5) {
            canvasButton("plus", help: "Add a Matching Color", id: "theme-add-color", enabled: dot != nil && dotCount < 3) {
                guard var changed = dot else { return }
                changed.isGrey = false
                changed.harmony = ThemeHarmony.choices(for: dotCount + 1)[0]
                setDot(changed)
            }
            canvasButton("minus", help: "Remove a Color", id: "theme-remove-color", enabled: dot != nil && dotCount > 1) {
                guard var changed = dot else { return }
                changed.harmony = ThemeHarmony.choices(for: dotCount - 1)[0]
                setDot(changed)
            }
            canvasButton("arrow.triangle.2.circlepath", help: "Match Another Way", id: "theme-cycle-harmony", enabled: dot != nil && dotCount >= 2) {
                guard var changed = dot else { return }
                let choices = ThemeHarmony.choices(for: dotCount)
                let index = choices.firstIndex(of: changed.harmony) ?? -1
                changed.harmony = choices[(index + 1) % choices.count]
                setDot(changed)
            }
        }
    }

    private func canvasButton(_ symbol: String, help: String, id: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Spinne.ink.opacity(enabled ? 0.85 : 0.3))
                .frame(width: 30, height: 30)
                .background(Spinne.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(id)
    }

    private var appearanceButtons: some View {
        HStack(spacing: 6) {
            ForEach(AppearanceChoice.allCases, id: \.self) { choice in
                Button {
                    choice.apply()
                } label: {
                    Image(systemName: choice.symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(appearance == choice ? SpinneColor.white : Spinne.ink.opacity(0.8))
                        .frame(width: 32, height: 32)
                        .background(appearance == choice ? Spinne.brand : Spinne.chip, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(choice.title)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(appearance == choice ? .isSelected : [])
                .accessibilityIdentifier("theme-appearance-\(choice.rawValue)")
            }
        }
    }

    // MARK: Presets

    private var presetRow: some View {
        HStack(spacing: 4) {
            pageButton("chevron.left", enabled: page > 0) { page -= 1 }
            // NB: Nine of 26 and their gaps are 282 wide, inside the 292 the arrows leave; at 34 they ran past the
            //     picker's edges, which cut the first and last and pushed the arrows out of sight.
            HStack(spacing: 6) {
                ForEach(Array(ThemePickerPresets.pages[page].enumerated()), id: \.offset) { index, preset in
                    PresetSwatch(dot: preset, isSelected: dot == preset) {
                        setDot(preset)
                    }
                    .accessibilityLabel("Preset \(page * 9 + index + 1)")
                    .accessibilityIdentifier("theme-preset")
                }
            }
            .id(page)
            .transition(.opacity)
            .frame(maxWidth: .infinity)
            pageButton("chevron.right", enabled: page < ThemePickerPresets.pages.count - 1) { page += 1 }
        }
        .animation(.easeOut(duration: 0.2), value: page)
    }

    private func pageButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Spinne.ink3.opacity(enabled ? 1 : 0.35))
                .frame(width: 20, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .accessibilityLabel(symbol == "chevron.left" ? "Previous Presets" : "Next Presets")
    }
}

// The canvas's web (LAD-69): twelve spokes from the middle, and rings of thread between them.
private struct WebGrid: View {
    let inset: CGFloat

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let reach = min(size.width, size.height) / 2 - inset
            let spokes = 12, rings = 6
            func at(_ index: Int, _ fraction: CGFloat) -> CGPoint {
                let angle = Double(index) / Double(spokes) * 2 * .pi
                return CGPoint(x: center.x + cos(angle) * reach * fraction, y: center.y + sin(angle) * reach * fraction)
            }
            var web = Path()
            for index in 0..<spokes {
                web.move(to: center)
                web.addLine(to: at(index, 1.08))
            }
            for ring in 1...rings {
                let fraction = CGFloat(ring) / CGFloat(rings)
                web.move(to: at(0, fraction))
                for index in 1...spokes {
                    web.addLine(to: at(index % spokes, fraction))
                }
            }
            context.stroke(web, with: .style(Spinne.ink.opacity(0.13)), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

private struct ColorDot: View {
    let color: ThemeColor
    let size: CGFloat
    let border: CGFloat

    var body: some View {
        Circle()
            .fill(color.color)
            .overlay(Circle().strokeBorder(.white, lineWidth: border))
            .shadow(color: Color.black.opacity(0.25), radius: 1.5, y: 1)
            .frame(width: size, height: size)
    }
}

// A preset: its colours, as two glows from the top corners over the first.
private struct PresetSwatch: View {
    let dot: ThemeDot
    let isSelected: Bool
    let action: () -> Void
    @State private var isPressed = false
    @State private var isHovered = false

    var body: some View {
        let colors = dot.colors
        // A spool: its colours as flat slices, the first the larger (LAD-69).
        ZStack {
            Circle().fill(colors[0].color)
            if colors.count > 1 {
                Slice(from: colors.count > 2 ? 0.5 : 0.5, to: colors.count > 2 ? 0.75 : 1).fill(colors[1].color)
            }
            if colors.count > 2 {
                Slice(from: 0.75, to: 1).fill(colors[2].color)
            }
        }
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Spinne.ink.opacity(0.12), lineWidth: 1))
            .padding(isSelected ? 3 : 0)
            .overlay(Circle().strokeBorder(Spinne.brandInk, lineWidth: isSelected ? 2 : 0))
            .frame(width: 26, height: 26)
            .scaleEffect(isPressed ? 0.95 : (isHovered ? 1.08 : 1))
            .animation(.easeOut(duration: 0.1), value: isPressed)
            .animation(.easeOut(duration: 0.1), value: isHovered)
            .contentShape(Circle())
            .onHover { isHovered = $0 }
            .onTapGesture(perform: action)
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in isPressed = true }.onEnded { _ in isPressed = false })
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, action)
    }
}

// A slice of a circle, from one fraction of a turn to another, starting at the top.
private struct Slice: Shape {
    let from: Double
    let to: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        path.move(to: center)
        path.addArc(center: center, radius: max(rect.width, rect.height), startAngle: .degrees(from * 360 - 90), endAngle: .degrees(to * 360 - 90), clockwise: false)
        path.closeSubpath()
        return path
    }
}

// How strongly the colour shows: a thread, slack when weak and pulled taut as the ring goes right (LAD-69).
struct WaveSlider: View {
    @Binding var value: Double
    @Environment(\.isEnabled) private var isEnabled
    @State private var lastTick = -1

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let clamped = min(max(value, 0), 1)
            let thumbX = 8 + (width - 16) * clamped
            ZStack(alignment: .leading) {
                thread(width: width, height: height, slack: 1 - clamped)
                    .stroke(Spinne.mark.opacity(0.6), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                thread(width: width, height: height, slack: 1 - clamped)
                    .stroke(Spinne.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .mask(alignment: .leading) { Rectangle().frame(width: thumbX) }
                Circle()
                    .fill(Spinne.surface)
                    .overlay(Circle().strokeBorder(Spinne.ink, lineWidth: 2))
                    .frame(width: 18, height: 18)
                    .position(x: thumbX, y: threadY(at: thumbX, width: width, height: height, slack: 1 - clamped))
                    .shadow(color: Color.black.opacity(0.2), radius: 1, y: 1)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard isEnabled else { return }
                value = min(max((drag.location.x - 8) / max(width - 16, 1), 0), 1)
                let step = Int(value * 10)
                if step != lastTick {
                    lastTick = step
                    tick()
                }
            })
        }
        .frame(height: 36)
        // To assistive apps this is a slider from 0 to 100, which it is: VoiceOver says so and takes its own keys.
        .accessibilityRepresentation {
            Slider(value: percent, in: 0...100, step: 1) {
                Text("Color Strength")
            }
            .accessibilityValue("\(Int(percent.wrappedValue))%")
        }
    }

    // The strength in whole percent, for the slider that assistive apps see.
    private var percent: Binding<Double> {
        Binding(get: { (min(max(value, 0), 1) * 100).rounded() }, set: { value = min(max($0 / 100, 0), 1) })
    }

    // The thread sags in the middle by its slack, as a thread between two pins.
    private func threadY(at x: CGFloat, width: CGFloat, height: CGFloat, slack: Double) -> CGFloat {
        let t = Double((x - 4) / max(width - 8, 1))
        return height / 2 - 6 + CGFloat(4 * t * (1 - t) * slack) * 12
    }

    private func thread(width: CGFloat, height: CGFloat, slack: Double) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 4, y: threadY(at: 4, width: width, height: height, slack: slack)))
            var x: CGFloat = 5
            while x <= width - 4 {
                path.addLine(to: CGPoint(x: x, y: threadY(at: x, width: width, height: height, slack: slack)))
                x += 1
            }
        }
    }

    private func wave(width: CGFloat, height: CGFloat, amplitude: Double) -> Path {
        Path { path in
            let middle = height / 2
            let reach = (height / 2 - 8) * amplitude
            let waves = 6.0
            path.move(to: CGPoint(x: 4, y: middle))
            var x: CGFloat = 4
            while x <= width - 4 {
                let phase = Double((x - 4) / max(width - 8, 1)) * waves * 2 * .pi
                path.addLine(to: CGPoint(x: x, y: middle - reach * sin(phase)))
                x += 1
            }
        }
    }
}

// The texture: a ring of sixteen dots, lit up to the amount, with a tick that turns with it. A tap changes the kind
// (none, grain, sand, denim, tweed); a turn, as a drag around it, the amount.
struct TextureDial: View {
    @Binding var kind: TextureKind
    @Binding var amount: Double
    @State private var lastStep = -1
    @State private var isDragging = false

    private let steps = 16

    var body: some View {
        let size: CGFloat = 60
        let shown = kind == .none ? 0 : amount
        ZStack {
            ForEach(0..<steps, id: \.self) { index in
                let angle = Double(index) / Double(steps) * 2 * .pi - .pi / 2
                Circle()
                    .fill(Spinne.ink.opacity(Double(index) / Double(steps) < shown ? 0.75 : 0.2))
                    .frame(width: 3, height: 3)
                    .offset(x: cos(angle) * (size / 2 - 3), y: sin(angle) * (size / 2 - 3))
            }
            Circle()
                .fill(Spinne.chip)
                .overlay {
                    if kind != .none {
                        Circle()
                            .fill(ImagePaint(image: Image(decorative: kind.image, scale: 2), scale: 1))
                            .opacity(0.35 + 0.65 * amount)
                            .blendMode(.overlay)
                    }
                }
                .overlay(Circle().strokeBorder(Spinne.rule, lineWidth: 1))
                .frame(width: size * 0.66, height: size * 0.66)
            Capsule()
                .fill(Spinne.ink)
                .frame(width: 2.5, height: isDragging ? 14 : 12)
                .offset(y: -(size * 0.33 - 9))
                .rotationEffect(.radians(shown * 2 * .pi))
                .opacity(kind == .none ? 0.3 : 1)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { drag in
                isDragging = true
                if kind == .none {
                    kind = .grain
                }
                let dx = drag.location.x - size / 2, dy = drag.location.y - size / 2
                var turn = atan2(dx, -dy) / (2 * .pi)
                if turn < 0 { turn += 1 }
                let step = Int((turn * Double(steps)).rounded())
                amount = Double(min(step, steps)) / Double(steps)
                if step != lastStep {
                    lastStep = step
                    tick()
                }
            }
            .onEnded { _ in isDragging = false })
        .simultaneousGesture(TapGesture().onEnded {
            kind = kind.next
            if kind != .none, amount == 0 {
                amount = 10 / 16
            }
            tick()
        })
        .help("Texture: \(kind.title). Click to change it; drag around to set how much.")
        .accessibilityElement()
        .accessibilityLabel("Texture")
        // NB: A kind and an amount in one control, so it is no slider to assistive apps, as Color Strength is.
        .accessibilityValue(kind == .none ? "None" : "\(kind.title), \(Int(amount * 100))%")
        .accessibilityAction(named: "Change Texture") {
            kind = kind.next
            if kind != .none, amount == 0 {
                amount = 10 / 16
            }
        }
        .accessibilityAdjustableAction { direction in
            amount = min(max(amount + (direction == .increment ? 1 : -1) / Double(steps), 0), 1)
        }
    }
}
