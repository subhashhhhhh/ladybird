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

    // The icons offered at once, as in the design (LAD-68); the picker has the rest.
    private static let quickSymbols = ["briefcase.fill", "book.fill", "house.fill", "leaf.fill", "music.note", "gamecontroller.fill", "cup.and.saucer.fill"]
    // The colours offered at once: flat, one each.
    private static let quickColors: [ThemeColor] = [ThemeColor(0x2E / 255.0, 0x43 / 255.0, 0xA3 / 255.0), ThemeColor(0x1D / 255.0, 0x5B / 255.0, 0x73 / 255.0),
        ThemeColor(0x1E / 255.0, 0x66 / 255.0, 0x52 / 255.0), ThemeColor(0x7A / 255.0, 0x5A / 255.0, 0x12 / 255.0),
        ThemeColor(0x96 / 255.0, 0x30 / 255.0, 0x49 / 255.0), ThemeColor(0x5B / 255.0, 0x2F / 255.0, 0x8F / 255.0)]

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(0.8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("New Space")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                Text("Tabs, a colour and, if you like, its own sign-ins.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .entrance(isLeaving: isLeaving, order: 0)

            VStack(alignment: .leading, spacing: 6) {
                label("Name")
                HStack(spacing: 8) {
                    // NB: No room kept for an icon while there is neither an icon nor a letter to show.
                    if !icon.isEmpty || !trimmedName.isEmpty {
                        SpaceIconView(icon: icon, fallback: trimmedName.isEmpty ? nil : String(trimmedName.prefix(1)).uppercased(), size: 13)
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 16)
                            .accessibilityHidden(true)
                    }
                    TextField("Name", text: $name, prompt: Text("Name").foregroundStyle(.white.opacity(0.5)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white)
                        .focused($nameIsFocused)
                        .onSubmit(create)
                        .accessibilityIdentifier("create-space-name-field")
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .entrance(isLeaving: isLeaving, order: 1)

            VStack(alignment: .leading, spacing: 6) {
                label("Icon")
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 6), count: 5), alignment: .leading, spacing: 6) {
                    ForEach(Self.quickSymbols, id: \.self) { symbol in
                        let value = Space.symbolPrefix + symbol
                        let isOn = icon == value
                        Button { icon = isOn ? "" : value } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 14))
                                .foregroundStyle(isOn ? AnyShapeStyle(Spinne.fixedInk) : AnyShapeStyle(.white.opacity(0.85)))
                                .frame(width: 34, height: 34)
                                .background(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.12)), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(symbol.replacingOccurrences(of: ".fill", with: "").replacingOccurrences(of: ".", with: " "))
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .accessibilityIdentifier("create-space-icon-choice")
                    }
                    Button { showsIconPicker.toggle() } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 34, height: 34)
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help("More icons and emojis")
                    .accessibilityLabel("Icon")
                    .accessibilityIdentifier("create-space-icon-button")
                    .popover(isPresented: $showsIconPicker, arrowEdge: .trailing) {
                        IconPicker(icon: $icon) { showsIconPicker = false }
                    }
                }
            }
            .entrance(isLeaving: isLeaving, order: 2)

            VStack(alignment: .leading, spacing: 6) {
                label("Colour")
                HStack(spacing: 7) {
                    ForEach(Array(Self.quickColors.enumerated()), id: \.offset) { _, color in
                        let isOn = theme.colors == [color]
                        Button { theme = SpaceTheme(name: SpaceTheme.custom, colors: [color]) } label: {
                            Circle()
                                .fill(color.color)
                                .overlay(Circle().strokeBorder(.white.opacity(isOn ? 1 : 0.7), lineWidth: isOn ? 2.5 : 1.5))
                                .frame(width: 24, height: 24)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Colour")
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .accessibilityIdentifier("create-space-colour")
                    }
                    Button { showsThemePicker.toggle() } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .overlay(Circle().strokeBorder(.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.borderless)
                    .help("More colours")
                    .accessibilityLabel("Theme")
                    .accessibilityIdentifier("create-space-theme-button")
                    .popover(isPresented: $showsThemePicker, arrowEdge: .trailing) {
                        ThemePicker(theme: $theme)
                    }
                }
            }
            .entrance(isLeaving: isLeaving, order: 3)

            VStack(alignment: .leading, spacing: 6) {
                label("Sign-ins")
                HStack(spacing: 0) {
                    signInChoice("Shared", separate: false)
                    signInChoice("Separate", separate: true)
                }
                .padding(3)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Sign-ins")
                .accessibilityValue(keepsSitesApart ? "Separate" : "Shared")
                .accessibilityIdentifier("create-space-sign-ins")
                Text(keepsSitesApart
                    ? "\(trimmedName.isEmpty ? "This Space" : trimmedName) keeps its own cookies: sites here won't see you signed in from your other Spaces."
                    : "Sites here see you signed in, as in your other Spaces.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .entrance(isLeaving: isLeaving, order: 4)

            VStack(spacing: 8) {
                Button(action: create) {
                    Text("Create Space")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Spinne.fixedInk.opacity(canCreate ? 1 : 0.45))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(.white.opacity(canCreate ? 1 : 0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!canCreate)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("create-space-create-button")
                Button(action: cancel) {
                    Text("Cancel")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("create-space-cancel-button")
            }
            .padding(.top, 2)
            .entrance(isLeaving: isLeaving, order: 5)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.top, 14)
        .padding(.horizontal, 8)
        .onExitCommand(perform: cancel)
        .accessibilityAction(.escape, cancel)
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

    private func signInChoice(_ title: String, separate: Bool) -> some View {
        let isOn = keepsSitesApart == separate
        return Button { keepsSitesApart = separate } label: {
            HStack(spacing: 6) {
                if separate { Image(systemName: "person.2.fill").font(.system(size: 11)) }
                Text(title).font(.system(size: 13, weight: isOn ? .semibold : .regular))
            }
            .foregroundStyle(isOn ? AnyShapeStyle(Spinne.fixedInk) : AnyShapeStyle(.white.opacity(0.85)))
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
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
