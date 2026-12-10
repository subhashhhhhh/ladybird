/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import SwiftUI

// Spinne's own design language (LAD-65): ink on lilac paper for light surfaces, each Space's colour for the sidebar, and
// threads where things hang together.
enum Spinne {
    static let ink = Color(red: 0x1E / 255, green: 0x15 / 255, blue: 0x46 / 255)
    static let ink2 = Color(red: 0x4A / 255, green: 0x41 / 255, blue: 0x70 / 255)
    static let ink3 = Color(red: 0x5E / 255, green: 0x55 / 255, blue: 0x82 / 255)
    static let brand = Color(red: 0x2B / 255, green: 0x1D / 255, blue: 0x63 / 255)
    static let paper = Color(red: 0xEE / 255, green: 0xE8 / 255, blue: 0xFA / 255)
    static let paper2 = Color(red: 0xF5 / 255, green: 0xF2 / 255, blue: 0xFC / 255)
    static let rule = Color(red: 0xDE / 255, green: 0xD6 / 255, blue: 0xF1 / 255)
    static let tint = Color(red: 0xE6 / 255, green: 0xDE / 255, blue: 0xFA / 255)
    static let mark = Color(red: 0xB9 / 255, green: 0xA8 / 255, blue: 0xEE / 255)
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
