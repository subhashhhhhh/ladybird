/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import SwiftUI

// Spinne's own design language (LAD-65): ink on lilac paper for light surfaces, each Space's colour for the sidebar, and
// threads where things hang together. In Dark the paper is deep ink and the ink is pale, so every surface drawn with these
// follows Spinne's Light or Dark (LAD-69) without knowing of it.
enum Spinne {
    // The main text, and the two quieter steps under it.
    static let ink = dynamic(light: 0x1E1546, dark: 0xF2EFFC)
    static let ink2 = dynamic(light: 0x4A4170, dark: 0xC6BFE0)
    static let ink3 = dynamic(light: 0x5E5582, dark: 0xA49CC6)
    // What white text sits on: the chosen row, the main button.
    static let brand = dynamic(light: 0x2B1D63, dark: 0x6F59D6)
    // The brand as text or a mark on a surface.
    static let brandInk = dynamic(light: 0x2B1D63, dark: 0xB9A8EE)
    // The ground of a window, the lighter ground beside it, and the cards on them.
    static let paper = dynamic(light: 0xEEE8FA, dark: 0x171330)
    static let paper2 = dynamic(light: 0xF5F2FC, dark: 0x1D1839)
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x272147)
    // A hairline between rows and around cards.
    static let rule = dynamic(light: 0xDED6F1, dark: 0x3A3360)
    // A quiet fill: a hovered or chosen row, the trough of a segmented choice, and the chip chosen in it.
    static let tint = dynamic(light: 0xE6DEFA, dark: 0x352E5E)
    static let chip = dynamic(light: 0xFFFFFF, dark: 0x4B4284)
    static let mark = dynamic(light: 0xB9A8EE, dark: 0x8E7AE0)
    // What a destructive action is written in.
    static let danger = dynamic(light: 0xB3261F, dark: 0xFF8A80)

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
