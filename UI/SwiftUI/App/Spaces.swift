/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import SwiftUI

// A colour of a theme, in sRGB.
struct ThemeColor: Codable, Equatable, Hashable {
    var red: Double
    var green: Double
    var blue: Double

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(_ color: Color) {
        let resolved = NSColor(color).usingColorSpace(.sRGB) ?? .black
        self.init(Double(resolved.redComponent), Double(resolved.greenComponent), Double(resolved.blueComponent))
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

    // https://www.w3.org/TR/WCAG21/#dfn-relative-luminance
    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func mixed(with other: ThemeColor, by amount: Double) -> ThemeColor {
        ThemeColor(red + (other.red - red) * amount, green + (other.green - green) * amount, blue + (other.blue - blue) * amount)
    }

    func scaled(by factor: Double) -> ThemeColor {
        ThemeColor(red * factor, green * factor, blue * factor)
    }
}

// What a Space colours the sidebar and the frame around the page with (LAD-50): a colour, or a gradient of two or three,
// at an angle, as strong as the user likes, with a grain if they like. Purple is the private window's, so no preset has it.
struct SpaceTheme: Codable, Equatable, Identifiable {
    var name: String
    var colors: [ThemeColor]
    // Degrees, clockwise from the top: 90 runs left to right.
    var angle: Double = 135
    // How much of the colours shows, against a neutral grey: 0 to 1.
    var intensity: Double = 1
    // How much grain is over the colours: 0 to 1.
    var texture: Double = 0
    // The kind of texture: grain if none is named, as before there were kinds (LAD-63).
    var textureKind: TextureKind?
    // Where the picker's dot is, for a theme made with it, so that it opens where it was (LAD-63).
    var dot: ThemeDot?

    var id: String { name }

    static let custom = "Custom"

    // Our own presets: solid colours, then gradients.
    static let presets: [SpaceTheme] = [
        // NB: The first four are the design's own Space colours (LAD-65): #1E6652, #2E43A3, #A8501F and #963049.
        SpaceTheme(name: "Forest", colors: [ThemeColor(0.118, 0.4, 0.322)]),
        SpaceTheme(name: "Ocean", colors: [ThemeColor(0.18, 0.263, 0.639)]),
        SpaceTheme(name: "Sunset", colors: [ThemeColor(0.659, 0.314, 0.122)]),
        SpaceTheme(name: "Rose", colors: [ThemeColor(0.588, 0.188, 0.286)]),
        SpaceTheme(name: "Slate", colors: [ThemeColor(0.24, 0.27, 0.31)]),
        SpaceTheme(name: "Sand", colors: [ThemeColor(0.47, 0.4, 0.27)]),
        SpaceTheme(name: "Lagoon", colors: [ThemeColor(0.08, 0.36, 0.42), ThemeColor(0.13, 0.22, 0.45)], angle: 160),
        SpaceTheme(name: "Ember", colors: [ThemeColor(0.52, 0.16, 0.14), ThemeColor(0.58, 0.36, 0.12)], angle: 200, texture: 0.3),
        SpaceTheme(name: "Moss", colors: [ThemeColor(0.22, 0.33, 0.16), ThemeColor(0.12, 0.27, 0.25), ThemeColor(0.3, 0.3, 0.18)], angle: 120),
        SpaceTheme(name: "Dusk", colors: [ThemeColor(0.16, 0.18, 0.36), ThemeColor(0.42, 0.22, 0.3)], angle: 180, texture: 0.2),
    ]

    static var forest: SpaceTheme { presets[0] }

    static let privateWindow = SpaceTheme(name: "Private", colors: [ThemeColor(0.25, 0.15, 0.38)])

    // The colour the theme stands for, as on a Space's button: the middle of its gradient.
    var color: Color { shownColors(dark: false)[1].color }

    // The theme a new Space gets: the first preset that no Space has, or else the next after the last.
    static func next(after themes: [SpaceTheme]) -> SpaceTheme {
        if let unused = presets.first(where: { preset in !themes.contains { $0.name == preset.name } }) {
            return unused
        }
        let last = themes.last.flatMap { theme in presets.firstIndex { $0.name == theme.name } } ?? -1
        return presets[(last + 1) % presets.count]
    }

    static func preset(named name: String) -> SpaceTheme? {
        presets.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    // The colours as shown: three stops always, so that switching Spaces animates from one gradient to the other, toned by
    // the intensity, a little lighter in light mode, and dark enough that the sidebar's white text reads on them. White
    // text has a contrast of 4.5:1 on a colour of luminance 0.183 or less.
    func shownColors(dark: Bool) -> [ThemeColor] {
        let neutral = ThemeColor(0.2, 0.2, 0.22)
        let stops: [ThemeColor]
        switch colors.count {
        case 0: stops = [neutral, neutral, neutral]
        case 1: stops = [colors[0], colors[0], colors[0]]
        case 2: stops = [colors[0], colors[0].mixed(with: colors[1], by: 0.5), colors[1]]
        default: stops = Array(colors.prefix(3))
        }
        let maximumLuminance = 0.183
        return stops.map { stop in
            var color = stop.mixed(with: neutral, by: 1 - min(max(intensity, 0), 1))
            // NB: In Light, the Space's colour is itself, flat and full, as in the design (LAD-65): mixed with white it
            //     went chalky under the white text. In Dark it is deep: mostly night, the colour still telling the Spaces
            //     apart.
            if dark {
                color = color.mixed(with: ThemeColor(0.05, 0.05, 0.08), by: 0.5)
            }
            // Darkening scales the luminance by about the square of the factor's gamma; a few steps get it under.
            var steps = 0
            while color.luminance > maximumLuminance, steps < 20 {
                color = color.scaled(by: 0.93)
                steps += 1
            }
            return color
        }
    }

    // What the sidebar store keeps: a preset's name, as before themes could be edited, or the theme as JSON.
    var storedValue: String {
        if let preset = Self.preset(named: name), preset == self {
            return preset.name.lowercased()
        }
        guard let data = try? JSONEncoder().encode(self), let json = String(data: data, encoding: .utf8) else {
            return Self.forest.name.lowercased()
        }
        return json
    }

    init(name: String, colors: [ThemeColor], angle: Double = 135, intensity: Double = 1, texture: Double = 0) {
        self.name = name
        self.colors = colors
        self.angle = angle
        self.intensity = intensity
        self.texture = texture
    }

    init(storedValue: String) {
        if let preset = Self.preset(named: storedValue) {
            self = preset
        } else if let data = storedValue.data(using: .utf8), let theme = try? JSONDecoder().decode(SpaceTheme.self, from: data), !theme.colors.isEmpty {
            self = theme
        } else {
            self = Self.forest
        }
    }
}

// A theme drawn: its gradient at its angle, with its grain, as the sidebar and the frame around the page show it.
struct ThemeBackground: View {
    let theme: SpaceTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let radians = (theme.angle - 90) * .pi / 180
        let dx = cos(radians) / 2
        let dy = sin(radians) / 2
        LinearGradient(colors: theme.shownColors(dark: colorScheme == .dark).map(\.color),
            startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy), endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy))
            .overlay {
                let kind = theme.textureKind ?? .grain
                if theme.texture > 0, kind != .none {
                    Rectangle()
                        .fill(ImagePaint(image: Image(decorative: kind.image, scale: 2), scale: 1))
                        .opacity(min(theme.texture, 1) * kind.strength)
                        .blendMode(.overlay)
                }
            }
            .accessibilityHidden(true)
    }
}

// A named set of tabs in a window, as Arc's and Zen's Spaces. The window shows one at a time.
struct Space: Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var icon: String = ""
    var theme: SpaceTheme = .forest
    // A Space that keeps its sites apart has a container of its own: its tabs' cookies, storage, caches and permissions
    // are the container's, apart from every other Space's and window's. The ID outlives the Space's own, which changes
    // when a closed window comes back.
    var containerID: String?
    var keepsSitesApart: Bool { containerID != nil }

    // What the Space's button shows: its icon, or else the first letter of its name. An icon of the picker's Icons
    // (LAD-63) is a symbol's name after "symbol:", which badgeSymbol gives.
    var badge: String {
        let icon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if !icon.isEmpty, badgeSymbol == nil { return String(icon.prefix(1)) }
        return String(name.prefix(1)).uppercased()
    }

    static let symbolPrefix = "symbol:"

    var badgeSymbol: String? {
        icon.hasPrefix(Self.symbolPrefix) ? String(icon.dropFirst(Self.symbolPrefix.count)) : nil
    }

    static func personal() -> Space { Space(name: "Personal", theme: .forest) }

    var record: SidebarStore.SpaceRecord {
        SidebarStore.SpaceRecord(id: id, name: name, icon: icon, theme: theme.storedValue, container: containerID)
    }

    init(name: String, icon: String = "", theme: SpaceTheme = .forest) {
        self.name = name
        self.icon = icon
        self.theme = theme
    }

    init(record: SidebarStore.SpaceRecord) {
        id = record.id
        containerID = record.container
        name = record.name
        icon = record.icon
        theme = SpaceTheme(storedValue: record.theme)
    }
}

// The controls that make a theme of one's own (LAD-50): its colours, the gradient's angle, how strong the colours are,
// and the grain. Changing any makes the theme "Custom".
struct ThemeCustomizer: View {
    @Binding var theme: SpaceTheme

    private func update(_ change: (inout SpaceTheme) -> Void) {
        var changed = theme
        change(&changed)
        changed.name = SpaceTheme.custom
        theme = changed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Colors")
                ForEach(theme.colors.indices, id: \.self) { index in
                    ColorPicker("Color \(index + 1)", selection: Binding(
                        get: { theme.colors[min(index, theme.colors.count - 1)].color },
                        set: { color in update { $0.colors[index] = ThemeColor(color) } }), supportsOpacity: false)
                        .labelsHidden()
                        .accessibilityIdentifier("space-theme-color")
                }
                if theme.colors.count < 3 {
                    Button { update { $0.colors.append($0.colors.last ?? ThemeColor(0.3, 0.3, 0.3)) } } label: { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("Add a Color")
                        .accessibilityLabel("Add a Color")
                        .accessibilityIdentifier("space-theme-add-color-button")
                }
                if theme.colors.count > 1 {
                    Button { update { $0.colors.removeLast() } } label: { Image(systemName: "minus") }
                        .buttonStyle(.borderless)
                        .help("Remove a Color")
                        .accessibilityLabel("Remove a Color")
                        .accessibilityIdentifier("space-theme-remove-color-button")
                }
            }
            slider("Angle", value: theme.angle, range: 0...360, id: "space-theme-angle") { value in update { $0.angle = value } }
                .disabled(theme.colors.count < 2)
            slider("Intensity", value: theme.intensity, range: 0...1, id: "space-theme-intensity") { value in update { $0.intensity = value } }
            slider("Texture", value: theme.texture, range: 0...1, id: "space-theme-texture") { value in update { $0.texture = value } }
        }
        .font(.callout)
    }

    private func slider(_ title: String, value: Double, range: ClosedRange<Double>, id: String, set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).frame(width: 60, alignment: .leading)
            Slider(value: Binding(get: { value }, set: set), in: range)
                .accessibilityLabel(title)
                .accessibilityIdentifier(id)
        }
    }
}
