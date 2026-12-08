/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import SwiftUI

// The colours a Space can give the sidebar. Purple is the private window's, so no Space has it.
enum SpaceTheme: String, CaseIterable, Identifiable {
    case forest, ocean, sunset, rose, slate, sand

    var id: String { rawValue }
    var name: String { rawValue.capitalized }

    var color: Color {
        switch self {
        case .forest: Color(red: 0.16, green: 0.35, blue: 0.27)
        case .ocean: Color(red: 0.13, green: 0.29, blue: 0.45)
        case .sunset: Color(red: 0.55, green: 0.29, blue: 0.16)
        case .rose: Color(red: 0.52, green: 0.2, blue: 0.3)
        case .slate: Color(red: 0.24, green: 0.27, blue: 0.31)
        case .sand: Color(red: 0.47, green: 0.4, blue: 0.27)
        }
    }

    // The theme a new Space gets: the first that no Space has, or else the next after the last.
    static func next(after themes: [SpaceTheme]) -> SpaceTheme {
        if let unused = allCases.first(where: { !themes.contains($0) }) {
            return unused
        }
        let last = themes.last.flatMap { allCases.firstIndex(of: $0) } ?? -1
        return allCases[(last + 1) % allCases.count]
    }
}

// A named set of tabs in a window, as Arc's and Zen's Spaces. The window shows one at a time.
struct Space: Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var icon: String = ""
    var theme: SpaceTheme = .forest

    // What the Space's button shows: its icon, or else the first letter of its name.
    var badge: String {
        let icon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if !icon.isEmpty { return String(icon.prefix(1)) }
        return String(name.prefix(1)).uppercased()
    }

    static func personal() -> Space { Space(name: "Personal", theme: .forest) }

    var record: SidebarStore.SpaceRecord {
        SidebarStore.SpaceRecord(id: id, name: name, icon: icon, theme: theme.rawValue)
    }

    init(name: String, icon: String = "", theme: SpaceTheme = .forest) {
        self.name = name
        self.icon = icon
        self.theme = theme
    }

    init(record: SidebarStore.SpaceRecord) {
        id = record.id
        name = record.name
        icon = record.icon
        theme = SpaceTheme(rawValue: record.theme) ?? .forest
    }
}
