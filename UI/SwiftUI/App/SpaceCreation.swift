/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import SwiftUI

// A new Space is set up in the sidebar itself, as in Zen (LAD-63): its icon and name, whether its sites are kept
// separate, and its theme, which the window shows as it changes. Create keeps it; Cancel takes it away.
struct CreateSpaceForm: View {
    let window: WindowModel
    @State private var name = ""
    @State private var icon = ""
    @State private var theme: SpaceTheme
    @State private var keepsSitesApart = false
    @State private var showsIconPicker = false
    @State private var showsThemePicker = false
    @State private var isLeaving = false
    @FocusState private var nameIsFocused: Bool

    init(window: WindowModel) {
        self.window = window
        _theme = State(initialValue: window.activeSpace.theme)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canCreate: Bool { !trimmedName.isEmpty && window.isSpaceNameAvailable(trimmedName, for: window.creatingSpaceID) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text("Create a Space")
                    .font(.system(size: 17, weight: .semibold))
                Text("Spaces keep your tabs apart, each with its own look.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white)
            .padding(.top, 36)
            .padding(.bottom, 26)
            .entrance(isLeaving: isLeaving, order: 0)

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button { showsIconPicker.toggle() } label: {
                        SpaceIconView(icon: icon, fallback: trimmedName.isEmpty ? nil : String(trimmedName.prefix(1)).uppercased(), size: 16)
                            .frame(width: 26, height: 26)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: icon.isEmpty ? [3, 2] : [])))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("Choose an Icon")
                    .accessibilityLabel("Icon")
                    .accessibilityIdentifier("create-space-icon-button")
                    .popover(isPresented: $showsIconPicker, arrowEdge: .bottom) {
                        IconPicker(icon: $icon) { showsIconPicker = false }
                    }
                    TextField("Space Name", text: $name)
                        .textFieldStyle(.plain)
                        .foregroundStyle(.white)
                        .focused($nameIsFocused)
                        .onSubmit(create)
                        .accessibilityIdentifier("create-space-name-field")
                }
                .padding(.vertical, 7)
                .padding(.horizontal, 8)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .entrance(isLeaving: isLeaving, order: 1)

                HStack {
                    Text("Sign-ins")
                        .foregroundStyle(.white.opacity(0.85))
                        .help("Whether this Space shares sign-ins with the others, or keeps its own")
                    Spacer()
                    Menu {
                        Button("Shared with Other Spaces") { keepsSitesApart = false }
                        Button("Kept Separate") { keepsSitesApart = true }
                    } label: {
                        HStack(spacing: 4) {
                            if keepsSitesApart {
                                SeparateSitesMark(size: 11)
                            }
                            Text(keepsSitesApart ? "Separate" : "Shared")
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.vertical, 4)
                    .padding(.horizontal, 8)
                    .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityIdentifier("create-space-sign-ins")
                }
                .font(.system(size: 13))
                .padding(.vertical, 4)
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .entrance(isLeaving: isLeaving, order: 2)

                Button { showsThemePicker.toggle() } label: {
                    HStack(spacing: 8) {
                        ThemeBackground(theme: theme)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                            .frame(width: 16, height: 16)
                        Text("Theme…")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("create-space-theme-button")
                .popover(isPresented: $showsThemePicker, arrowEdge: .trailing) {
                    ThemePicker(theme: $theme)
                }
                .entrance(isLeaving: isLeaving, order: 3)
            }

            Spacer(minLength: 20)

            VStack(spacing: 8) {
                Button(action: create) {
                    Text("Create Space")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(theme.color.opacity(canCreate ? 1 : 0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.12)))
                        .foregroundStyle(.white.opacity(canCreate ? 1 : 0.5))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!canCreate)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("create-space-create-button")
                Button(action: cancel) {
                    Text("Cancel")
                        .font(.system(size: 13))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .foregroundStyle(.white.opacity(0.85))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("create-space-cancel-button")
            }
            .padding(.bottom, 10)
            .entrance(isLeaving: isLeaving, order: 4)
        }
        .padding(.horizontal, 10)
        .onExitCommand(perform: cancel)
        .onChange(of: theme) { _, changed in window.previewTheme = changed }
        .onAppear {
            window.previewTheme = theme
            // NB: The page view or the address field may have the keyboard, and keep it from SwiftUI's focus unless
            //     AppKit lets go of it first.
            DispatchQueue.main.async {
                window.nsWindow?.makeFirstResponder(nil)
                nameIsFocused = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Create a Space")
        .accessibilityIdentifier("create-space-form")
    }

    private func create() {
        guard canCreate, !isLeaving else { return }
        leave { window.finishCreatingSpace(name: trimmedName, icon: icon, theme: theme, keepsSitesApart: keepsSitesApart) }
    }

    private func cancel() {
        guard !isLeaving else { return }
        leave { window.cancelCreatingSpace() }
    }

    // The fields go one after another, down and out of focus, and then the Space shows (as Zen's form leaves).
    private func leave(then finish: @escaping () -> Void) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(.spring(duration: 0.3, bounce: 0)) { isLeaving = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : 0.3)) { finish() }
    }
}

private struct Entrance: ViewModifier {
    let isLeaving: Bool
    let order: Int

    func body(content: Content) -> some View {
        content
            .offset(y: isLeaving ? 20 : 0)
            .opacity(isLeaving ? 0 : 1)
            .blur(radius: isLeaving ? 2 : 0)
            .animation(.spring(duration: 0.3, bounce: 0).delay(Double(order) * 0.03), value: isLeaving)
    }
}

private extension View {
    func entrance(isLeaving: Bool, order: Int) -> some View {
        modifier(Entrance(isLeaving: isLeaving, order: order))
    }
}

// A Space's icon: an emoji or a letter, or one of the picker's symbols.
struct SpaceIconView: View {
    let icon: String
    var fallback: String?
    var size: CGFloat = 12

    var body: some View {
        if icon.hasPrefix(Space.symbolPrefix) {
            Image(systemName: String(icon.dropFirst(Space.symbolPrefix.count)))
                .font(.system(size: size * 0.9, weight: .medium))
        } else if !icon.isEmpty {
            Text(icon).font(.system(size: size))
        } else if let fallback {
            Text(fallback).font(.system(size: size * 0.9, weight: .semibold))
        } else {
            Color.clear
        }
    }
}

// The icon picker: Emojis, which a search finds by name, and Icons; and none.
struct IconPicker: View {
    @Binding var icon: String
    let onPick: () -> Void
    @State private var tab = Tab.emojis
    @State private var search = ""

    private enum Tab {
        case emojis, icons
    }

    private let columns = Array(repeating: GridItem(.fixed(28), spacing: 5), count: 7)

    private var emojis: [(String, String)] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return SpaceIcons.emojis }
        return SpaceIcons.emojis.filter { $0.1.contains(query) }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Spacer()
                tabButton("Emojis", .emojis)
                tabButton("Icons", .icons)
                Spacer()
                Button {
                    icon = ""
                    onPick()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("No Icon")
                .accessibilityLabel("No Icon")
                .accessibilityIdentifier("icon-picker-none")
            }
            if tab == .emojis {
                TextField("Search emojis", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("icon-picker-search")
            }
            ScrollView {
                LazyVGrid(columns: columns, spacing: 5) {
                    if tab == .emojis {
                        ForEach(emojis, id: \.0) { emoji, name in
                            cell(Text(emoji).font(.system(size: 18)), value: emoji, label: name)
                        }
                    } else {
                        ForEach(SpaceIcons.symbols, id: \.self) { symbol in
                            cell(Image(systemName: symbol).font(.system(size: 14)), value: Space.symbolPrefix + symbol, label: symbol)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(height: 230)
        }
        .padding(10)
        .frame(width: 250)
        .accessibilityIdentifier("icon-picker")
    }

    private func tabButton(_ title: String, _ value: Tab) -> some View {
        Button { tab = value } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(tab == value ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(tab == value ? .isSelected : [])
    }

    private func cell(_ content: some View, value: String, label: String) -> some View {
        Button {
            icon = value
            onPick()
        } label: {
            content
                .frame(width: 28, height: 28)
                .background(icon == value ? Color.primary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .accessibilityIdentifier("icon-picker-cell")
    }
}

enum SpaceIcons {
    // A set of emojis, each with the words a search finds it by.
    static let emojis: [(String, String)] = [
        ("😀", "grin smile happy"), ("😎", "cool sunglasses"), ("🤓", "nerd study"), ("🥳", "party celebrate"),
        ("😴", "sleep tired"), ("🤖", "robot bot ai"), ("👻", "ghost"), ("👾", "alien game"),
        ("🏠", "home house"), ("🏢", "office work building"), ("💼", "work briefcase job"), ("🎓", "school study graduate"),
        ("📚", "books read study"), ("📖", "book read"), ("✏️", "pencil write"), ("📝", "note write memo"),
        ("💻", "laptop computer code"), ("🖥️", "desktop computer"), ("⌨️", "keyboard type"), ("🧑‍💻", "developer code"),
        ("🛠️", "tools build fix"), ("⚙️", "settings gear"), ("🔧", "wrench fix"), ("🧪", "lab test science"),
        ("🔬", "science research"), ("🧠", "brain think"), ("💡", "idea light"), ("🚀", "rocket launch ship"),
        ("🎯", "target goal focus"), ("📈", "chart growth stocks"), ("💰", "money finance"), ("💳", "card pay shopping"),
        ("🛒", "cart shopping"), ("🎁", "gift present"), ("🛍️", "shopping bags"), ("🏦", "bank finance"),
        ("🎵", "music note"), ("🎧", "headphones music listen"), ("🎬", "movie film"), ("📺", "tv television watch"),
        ("🎮", "game play controller"), ("🎨", "art paint design"), ("📷", "camera photo"), ("🎤", "mic podcast sing"),
        ("⚽", "football soccer sport"), ("🏀", "basketball sport"), ("🏋️", "gym workout fitness"), ("🚴", "bike cycling"),
        ("🍕", "pizza food"), ("🍔", "burger food"), ("☕", "coffee cafe"), ("🍵", "tea"),
        ("🍳", "cooking recipe food"), ("🥗", "salad healthy food"), ("🍰", "cake dessert"), ("🍷", "wine drink"),
        ("✈️", "plane travel flight"), ("🧳", "luggage travel trip"), ("🗺️", "map travel"), ("🏖️", "beach holiday"),
        ("⛰️", "mountain hike"), ("🏕️", "camping outdoors"), ("🚗", "car drive"), ("🚆", "train travel"),
        ("🌍", "world earth globe"), ("🌙", "moon night"), ("☀️", "sun day"), ("⭐", "star favourite"),
        ("🔥", "fire hot"), ("⚡", "lightning fast power"), ("🌈", "rainbow"), ("❄️", "snow winter cold"),
        ("🌱", "plant grow seedling"), ("🌸", "flower blossom spring"), ("🌻", "sunflower"), ("🍀", "clover luck"),
        ("🐶", "dog pet"), ("🐱", "cat pet"), ("🦊", "fox"), ("🐼", "panda"),
        ("🐢", "turtle slow"), ("🐝", "bee"), ("🦋", "butterfly"), ("🐙", "octopus"),
        ("❤️", "heart love red"), ("💙", "heart blue"), ("💚", "heart green"), ("💛", "heart yellow"),
        ("🧡", "heart orange"), ("🖤", "heart black"), ("✨", "sparkles magic"), ("🎉", "party celebrate"),
        ("📅", "calendar date plan"), ("⏰", "alarm clock time"), ("📌", "pin"), ("🔖", "bookmark"),
        ("📬", "mail inbox"), ("💬", "chat message talk"), ("📞", "phone call"), ("🔒", "lock private secure"),
        ("🗂️", "folders files organise"), ("📦", "box package"), ("🧾", "receipt bills"), ("🏥", "health hospital"),
        ("💊", "medicine health"), ("🧘", "yoga calm meditate"), ("👶", "baby family"), ("👨‍👩‍👧", "family"),
    ]

    // Symbols for the Icons tab.
    static let symbols: [String] = [
        "house", "briefcase", "building.2", "graduationcap", "book", "books.vertical", "pencil", "doc.text",
        "laptopcomputer", "desktopcomputer", "keyboard", "chevron.left.forwardslash.chevron.right", "terminal", "hammer", "wrench.and.screwdriver", "gearshape",
        "flask", "atom", "brain", "lightbulb", "paperplane", "airplane", "car", "tram",
        "map", "globe", "mappin", "flag", "bell", "bookmark", "tag", "star",
        "heart", "bolt", "flame", "drop", "leaf", "tree", "sun.max", "moon",
        "cloud", "snowflake", "music.note", "headphones", "film", "tv", "gamecontroller", "paintpalette",
        "camera", "photo", "mic", "cart", "bag", "creditcard", "dollarsign", "chart.line.uptrend.xyaxis",
        "envelope", "bubble.left", "phone", "calendar", "clock", "lock", "key", "shield",
        "person", "person.2", "figure.walk", "dumbbell", "cup.and.saucer", "fork.knife", "pawprint", "puzzlepiece",
        "cube", "shippingbox", "archivebox", "folder", "tray", "sparkles", "wand.and.stars", "circle.grid.2x2",
    ]
}
