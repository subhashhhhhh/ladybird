/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import SwiftUI
import LadybirdBridge

// Containers of the user's own (LAD-27), as Firefox's and Zen's: a tab opened in one keeps its cookies, storage and
// caches with the container's, apart from every other tab's, so one site can be signed in to with several accounts
// side by side. The user makes as many as they like, each with a name, a colour and an icon, in Settings or from the
// menu of the sidebar's New Tab; that menu opens a tab in one.
//
// A tab of one of these may be in any Space, unlike a tab of a Space that keeps its sites apart (LAD-54), whose
// container is the Space's own and has no name. The engine keeps the data either way (LAD-26).

// The colours a container may have: Firefox's, by their names there, so its containers come over as they are.
enum ContainerColor: String, CaseIterable, Identifiable {
    case blue, turquoise, green, yellow, orange, red, pink, purple, toolbar

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toolbar: "Grey"
        default: rawValue.capitalized
        }
    }

    // NB: One tone each, to read on the sidebar's colours and on a page of Settings in Light and in Dark.
    var hex: UInt32 {
        switch self {
        case .blue: 0x2F9BF0
        case .turquoise: 0x00B8A0
        case .green: 0x3FB950
        case .yellow: 0xE5AC00
        case .orange: 0xF28B0C
        case .red: 0xEB5545
        case .pink: 0xEA4FC0
        case .purple: 0xA35BEF
        case .toolbar: 0x8E8E9E
        }
    }

    var color: Color { Color(hex: hex) }

    // The colour of a container from Firefox or Zen, by its name there; Zen has its own names for three of them.
    init(foreignName: String) {
        switch foreignName.lowercased() {
        case "cyan": self = .turquoise
        case "violet": self = .purple
        case "gray", "grey": self = .toolbar
        default: self = ContainerColor(rawValue: foreignName.lowercased()) ?? .blue
        }
    }

    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// The icons a container may have: Firefox's, by their names there, and a few more.
enum ContainerIcon: String, CaseIterable, Identifiable {
    case fingerprint, briefcase, dollar, cart, circle, gift, vacation, food, fruit, pet, tree, chill, fence
    case person, home, school, games, heart, star, bolt

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .fingerprint: "touchid"
        case .briefcase: "briefcase.fill"
        case .dollar: "dollarsign.circle.fill"
        case .cart: "cart.fill"
        case .circle: "circle.fill"
        case .gift: "gift.fill"
        case .vacation: "airplane"
        case .food: "fork.knife"
        case .fruit: "carrot.fill"
        case .pet: "pawprint.fill"
        case .tree: "tree.fill"
        case .chill: "sunglasses.fill"
        case .fence: "square.grid.3x3.fill"
        case .person: "person.fill"
        case .home: "house.fill"
        case .school: "graduationcap.fill"
        case .games: "gamecontroller.fill"
        case .heart: "heart.fill"
        case .star: "star.fill"
        case .bolt: "bolt.fill"
        }
    }

    // What assistive apps call it.
    var title: String {
        switch self {
        case .dollar: "Money"
        case .vacation: "Travel"
        case .chill: "Sunglasses"
        case .fence: "Grid"
        default: rawValue.capitalized
        }
    }
}

struct TabContainer: Identifiable, Equatable {
    var id: String
    var name: String
    var color: ContainerColor
    var icon: ContainerIcon

    init(id: String = UUID().uuidString.lowercased(), name: String, color: ContainerColor, icon: ContainerIcon) {
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
    }

    // NB: A colour or an icon this build doesn't know, as from a later one, shows as the first: the container stays.
    init(record: SidebarStore.ContainerRecord) {
        id = record.id
        name = record.name
        color = ContainerColor(rawValue: record.color) ?? .blue
        icon = ContainerIcon(rawValue: record.icon) ?? .fingerprint
    }

    var record: SidebarStore.ContainerRecord {
        SidebarStore.ContainerRecord(id: id, name: name, color: color.rawValue, icon: icon.rawValue)
    }

    // Its icon in its colour, for an AppKit menu, which draws a template image in the menu's own ink.
    var menuImage: NSImage? {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color.nsColor]))
        let image = NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        image?.isTemplate = false
        return image
    }
}

@Observable
@MainActor
final class ContainerStore {
    static let shared = ContainerStore()

    // NB: Read from the sidebar's file when first asked for after the profile's folder is known, not when the store
    //     is made: read before, the list was empty for the whole run.
    private var revision = 0
    @ObservationIgnored private var cache: [TabContainer]?

    private init() {}

    // The user's containers, in the order they made them.
    var containers: [TabContainer] {
        _ = revision
        if let cache {
            return cache
        }
        guard SidebarStore.shared.isReady else { return [] }
        let read = SidebarStore.shared.containers.map(TabContainer.init(record:))
        cache = read
        return read
    }

    func container(_ id: String?) -> TabContainer? {
        guard let id else { return nil }
        return containers.first { $0.id == id }
    }

    // Whether the ID is one of the user's containers, rather than a Space's own or none.
    func has(_ id: String?) -> Bool {
        container(id) != nil
    }

    private func write(_ containers: [TabContainer]) {
        guard SidebarStore.shared.isReady else { return }
        SidebarStore.shared.containers = containers.map(\.record)
        cache = containers
        revision += 1
    }

    static func cleaned(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func add(name: String, color: ContainerColor, icon: ContainerIcon) -> TabContainer? {
        let name = Self.cleaned(name)
        guard !name.isEmpty, SidebarStore.shared.isReady else { return nil }
        let container = TabContainer(name: name, color: color, icon: icon)
        write(containers + [container])
        return container
    }

    func update(_ container: TabContainer) {
        var changed = container
        changed.name = Self.cleaned(container.name)
        var all = containers
        guard !changed.name.isEmpty, let index = all.firstIndex(where: { $0.id == container.id }) else { return }
        all[index] = changed
        write(all)
    }

    // The container goes, and all it kept with it: its tabs close in every window, for good, as their sign-ins are
    // gone, and then the engine deletes its cookies, storage and caches.
    func remove(_ id: String) {
        guard has(id) else { return }
        for window in BrowserController.shared.allWindows {
            window.closeTabs(inContainer: id)
        }
        write(containers.filter { $0.id != id })
        LBTab.deleteContainer(id)
    }

    func tabCount(in id: String) -> Int {
        BrowserController.shared.allWindows.reduce(0) { $0 + $1.tabs.count { $0.containerID == id } }
    }

    // What a new container starts with: the first colour and the first icon no container has yet.
    var unusedColor: ContainerColor {
        ContainerColor.allCases.first { color in !containers.contains { $0.color == color } } ?? .blue
    }

    var unusedIcon: ContainerIcon {
        ContainerIcon.allCases.first { icon in !containers.contains { $0.icon == icon } } ?? .fingerprint
    }

    // Settings, at its Containers section, in a tab of the window.
    static func showSettings(in window: WindowModel?) {
        SettingsWindowModel.shared.pane = .containers
        NativePage.open(.settings, in: window)
    }
}

// MARK: - The card that adds or edits a container

struct ContainerEditorRequest: Identifiable {
    let id = UUID()
    // The container to edit, or nil for a new one.
    var container: TabContainer?
}

struct ContainerEditor: View {
    let request: ContainerEditorRequest
    let dismiss: () -> Void
    @State private var name = ""
    @State private var color = ContainerColor.blue
    @State private var icon = ContainerIcon.fingerprint
    @FocusState private var nameIsFocused: Bool

    private var cleanedName: String { ContainerStore.cleaned(name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ContainerBadge(color: color, icon: icon, size: 30)
                // NB: The card's identifier is on its heading: one on the card's stack replaced each field's.
                Text(request.container == nil ? "New Container" : "Edit Container")
                    .font(.headline)
                    .accessibilityIdentifier("container-editor")
            }
            TextField("Name", text: $name, prompt: Text("Work, Personal, a second account…"))
                .textFieldStyle(.roundedBorder)
                .focused($nameIsFocused)
                .onSubmit(save)
                .accessibilityLabel("Name")
                .accessibilityIdentifier("container-name-field")
            VStack(alignment: .leading, spacing: 8) {
                Text("Colour").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    ForEach(ContainerColor.allCases) { choice in
                        Button {
                            color = choice
                        } label: {
                            Circle()
                                .fill(choice.color)
                                .frame(width: 22, height: 22)
                                .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: color == choice ? 2 : 0).padding(2))
                                .overlay(Circle().strokeBorder(choice.color, lineWidth: color == choice ? 2 : 0).padding(-2))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.title)
                        .accessibilityAddTraits(color == choice ? .isSelected : [])
                        .accessibilityIdentifier("container-color-\(choice.rawValue)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Colour")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Icon").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 10), alignment: .leading, spacing: 4) {
                    ForEach(ContainerIcon.allCases) { choice in
                        Button {
                            icon = choice
                        } label: {
                            Image(systemName: choice.symbol)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(icon == choice ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.75)))
                                .frame(width: 30, height: 30)
                                .background(icon == choice ? AnyShapeStyle(color.color) : AnyShapeStyle(Color.primary.opacity(0.06)), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(choice.title)
                        .accessibilityAddTraits(icon == choice ? .isSelected : [])
                        .accessibilityIdentifier("container-icon-\(choice.rawValue)")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Icon")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("container-cancel-button")
                Button(request.container == nil ? "Add" : "Done", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(cleanedName.isEmpty)
                    .accessibilityIdentifier("container-done-button")
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            if let container = request.container {
                name = container.name
                color = container.color
                icon = container.icon
            } else {
                color = ContainerStore.shared.unusedColor
                icon = ContainerStore.shared.unusedIcon
            }
            // NB: The page view keeps the keyboard until it gives it up.
            DispatchQueue.main.async {
                if let window = NSApp.keyWindow, window.firstResponder is LBPageView {
                    window.makeFirstResponder(nil)
                }
                nameIsFocused = true
            }
        }
    }

    private func save() {
        guard !cleanedName.isEmpty else { return }
        if var container = request.container {
            container.name = cleanedName
            container.color = color
            container.icon = icon
            ContainerStore.shared.update(container)
        } else {
            ContainerStore.shared.add(name: cleanedName, color: color, icon: icon)
        }
        dismiss()
    }
}

// A container's icon, white on a rounded square of its colour.
struct ContainerBadge: View {
    let color: ContainerColor
    let icon: ContainerIcon
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: icon.symbol)
            .font(.system(size: size * 0.47, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.color, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

// A container's name beside its icon, in its colour on a wash of it: which container a tab is in, in the address
// field and in the command bar, as the label in Zen's address field.
struct ContainerChip: View {
    let container: TabContainer
    // On the sidebar's colours rather than on a light or dark surface.
    var isOnSidebar = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: container.icon.symbol)
                .font(.system(size: 10, weight: .semibold))
            Text(verbatim: container.name)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(isOnSidebar ? AnyShapeStyle(.white) : AnyShapeStyle(container.color.color))
        .padding(.horizontal, 7)
        .frame(height: 20)
        .background(container.color.color.opacity(isOnSidebar ? 0.85 : 0.16), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Container: \(container.name)"))
    }
}

// The items of a menu that opens a tab in a container: the containers, then adding one and managing them. For the
// File menu and the menu of the sidebar's empty space; the sidebar's New Tab has the same in its own menu.
struct ContainerTabMenuItems: View {
    let window: WindowModel?

    var body: some View {
        ForEach(ContainerStore.shared.containers) { container in
            Button {
                window?.composeNewTab(inContainer: container.id)
            } label: {
                Label {
                    Text(verbatim: container.name)
                } icon: {
                    if let image = container.menuImage {
                        Image(nsImage: image)
                    }
                }
            }
        }
        if !ContainerStore.shared.containers.isEmpty {
            Divider()
        }
        Button("Add New Container…") { window?.containerEditor = ContainerEditorRequest() }
        Button("Manage Containers") { ContainerStore.showSettings(in: window) }
    }
}

// MARK: - What a window does with them

extension WindowModel {
    // Opens the command bar for a new tab in the container: what is typed opens there.
    func composeNewTab(inContainer containerID: String) {
        guard !isPrivate, ContainerStore.shared.has(containerID) else {
            composeNewTab()
            return
        }
        composeNewTab()
        composingContainerID = containerID
    }

    // The container of the user's a tab opened now from the command bar goes in, if they chose one for it.
    var composingContainer: TabContainer? {
        isPrivate ? nil : ContainerStore.shared.container(composingContainerID)
    }

    // Whether the Space may hold the tab: a tab's pages keep their cookies and storage in its container, which it
    // can't leave. One of the user's containers goes in any Space; else the tab's must be the Space's own, or none
    // where the Space has none.
    func canHold(_ tab: TabModel, inSpace spaceID: String?) -> Bool {
        tab.containerID == container(ofSpace: spaceID) || ContainerStore.shared.has(tab.containerID)
    }

    // The container a tab that comes back opens in: the one it was in, if the user still has it, or its Space's.
    func container(restoring containerID: String?, inSpace spaceID: String?) -> String? {
        guard !isPrivate else { return nil }
        if let containerID, ContainerStore.shared.has(containerID) {
            return containerID
        }
        return container(ofSpace: spaceID)
    }

    // Closes the tabs of a container that is being removed, tiles too, for good.
    func closeTabs(inContainer containerID: String) {
        for tab in tabs where tab.containerID == containerID {
            if tab.isPinned {
                unpin(tab)
            }
            close(tab, keepForReopening: false)
        }
    }

    // The tab closes, and a tab at its address opens after it in the container, or in its Space's own for nil. Its
    // history, form data and sign-ins stay behind, as its pages can't leave their container.
    func reopen(_ tab: TabModel, inContainer containerID: String?) {
        guard !isPrivate, !tab.isPinned, let url = tab.url, tab.containerID != (containerID ?? container(ofSpace: tab.spaceID)),
            let copy = TabModel(isPrivate: false, container: containerID ?? container(ofSpace: tab.spaceID)) else { return }
        let wasShown = tab.id == selectedTabID
        copy.matchViewport(of: tab)
        copy.load(url)
        copy.spaceID = tab.spaceID
        copy.folderID = tab.folderID
        insert(copy, after: tab, activate: wasShown, joinsFolder: false)
        close(tab)
        saveSidebar()
    }
}
