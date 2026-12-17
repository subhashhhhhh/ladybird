/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// Spinne's Settings, a window of its own (LAD-72), in the design of the Settings mockups: the panes in a lilac list with a
// search, and each pane's settings in white cards under a large title. Every control is a setting the browser has; what
// only about:settings has yet is a link there from Advanced.

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, tabsAndSpaces, containers, search, privacy, adBlocking, passwords, sites, languages, advanced, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .tabsAndSpaces: "Tabs & Spaces"
        case .containers: "Containers"
        case .search: "Search"
        case .privacy: "Privacy"
        case .adBlocking: "Ad Blocking"
        case .passwords: "Passwords"
        case .sites: "Sites"
        case .languages: "Languages"
        case .advanced: "Advanced"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush.pointed"
        case .tabsAndSpaces: "square.grid.2x2.fill"
        case .containers: "person.2.fill"
        case .search: "magnifyingglass"
        case .privacy: "hand.raised.fill"
        case .adBlocking: "shield.lefthalf.filled"
        case .passwords: "key.fill"
        case .sites: "globe"
        case .languages: "character.bubble"
        case .advanced: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }

    // The words a search finds the pane by, besides its title.
    var keywords: String {
        switch self {
        case .general: "default browser startup open windows last time import bring"
        case .appearance: "light dark theme sidebar left right compact page card edge zoom text size websites"
        case .tabsAndSpaces: "spaces tabs memory sleep unload edit"
        case .containers: "containers accounts sign-ins cookies separate multi-account identity profiles"
        case .search: "engine google duckduckgo kagi bing suggestions"
        case .privacy: "tracking global privacy control gpc private window clear browsing data history cookies"
        case .adBlocking: "ads trackers content blocker filter lists easylist"
        case .passwords: "passwords sign-ins logins keychain"
        case .sites: "permissions camera microphone location notifications autoplay video sound"
        case .languages: "translate translation language"
        case .advanced: "crash reports background network all settings"
        case .about: "version licenses ladybird"
        }
    }
}

@MainActor
@Observable
final class SettingsWindowModel {
    static let shared = SettingsWindowModel()
    var pane = SettingsPane.general
}

struct SettingsWindowView: View {
    @Environment(\.nativePageSize) private var pageSize
    @Bindable private var model = SettingsWindowModel.shared
    @State private var search = ""

    private var panes: [SettingsPane] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return SettingsPane.allCases }
        return SettingsPane.allCases.filter { "\($0.title) \($0.keywords)".lowercased().contains(query) }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Spinne.ink3)
                    TextField("Search settings", text: $search)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("settings-search")
                }
                .font(.system(size: 14))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Spinne.rule))
                .padding(.bottom, 10)
                ForEach(panes) { pane in
                    let selected = model.pane == pane
                    Button { model.pane = pane } label: {
                        HStack(spacing: 12) {
                            Image(systemName: pane.symbol)
                                .font(.system(size: 12, weight: .medium))
                                .frame(width: 26, height: 26)
                                .background(selected ? SpinneColor.white.opacity(0.16) : Spinne.tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            Text(pane.title).font(.system(size: 14, weight: selected ? .semibold : .regular))
                            Spacer()
                        }
                        .foregroundStyle(selected ? SpinneColor.white : Spinne.ink)
                        .padding(.horizontal, 8)
                        .frame(height: 38)
                        .background(selected ? Spinne.brand : SpinneColor.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("settings-pane-\(pane.rawValue)")
                }
                if panes.isEmpty {
                    Text("No settings match.").font(.system(size: 13)).foregroundStyle(Spinne.ink2).padding(8)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, NativePageMetrics.top(pageSize) - 14)
            .frame(width: NativePageMetrics.sideWidth(pageSize))
            .frame(maxHeight: .infinity, alignment: .top)
            // NB: The list and the pane stand together in the middle of a wide page (see NativePageMetrics). The pane's
            //     scroll view keeps all the room to the right, so the page scrolls with the pointer anywhere there.
            .padding(.leading, NativePageMetrics.margin(pageSize, hasSide: true))

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(model.pane.title)
                        .font(.system(size: 28, weight: .bold))
                        .tracking(-0.4)
                        .padding(.bottom, 18)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("settings-title")
                    SettingsPaneView(pane: model.pane)
                        .id(model.pane)
                }
                .padding(.horizontal, 32)
                .padding(.top, NativePageMetrics.top(pageSize))
                .padding(.bottom, 32)
                .frame(maxWidth: NativePageMetrics.contentWidth, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(Spinne.ink)
        .tint(Spinne.brand)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-window")
        .onChange(of: search) { _, _ in
            if let first = panes.first, !panes.contains(model.pane) { model.pane = first }
        }
    }
}

// MARK: - The parts

// A group of settings: a muted heading over a white card, with a rule between its rows.
private struct SettingsGroup<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Spinne.ink3)
                    .padding(.leading, 6)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                _VariadicView.Tree(RuledRows()) { content }
            }
            .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Spinne.rule))
        }
        .padding(.bottom, 22)
    }
}

// The rows of a group, a rule between each and the next.
private struct RuledRows: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
            if index > 0 { Rectangle().fill(Spinne.rule).frame(height: 1) }
            child
        }
    }
}

// One setting: its name, a line on what it does, and its control at the right.
private struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control

    var body: some View {
        // NB: One gap between the words and the control, so the words run as far as they can before they wrap.
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail).font(.system(size: 12)).foregroundStyle(Spinne.ink2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            // NB: The control keeps its width and the words beside it wrap: in a narrow page its segments were cut
            //     ("Edge to e…").
            control
                .fixedSize()
                .layoutPriority(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

// A switch for a setting.
private struct SettingsSwitch: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(title, isOn: $isOn)
            .toggleStyle(.switch)
            .labelsHidden()
            .accessibilityLabel(title)
    }
}

// A choice of a few, as segments: the chosen one a white chip on lilac.
private struct Segments<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    // An id for each segment, for what drives the app: "settings-appearance" gives "settings-appearance-light".
    var segmentID: ((Value) -> String)?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.0 == selection
                Button { selection = option.0 } label: {
                    Text(option.1)
                        .font(.system(size: 13, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Spinne.ink : Spinne.ink2)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(selected ? Spinne.chip : SpinneColor.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .shadow(color: Color.black.opacity(selected ? 0.1 : 0), radius: 1, y: 0.5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.1)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(segmentID?(option.0) ?? "")
            }
        }
        .padding(3)
        .background(Spinne.tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        // NB: A group of its own, so an id given to the whole control names the group: without this it replaced each
        //     segment's own id, and three buttons shared "settings-appearance".
        .accessibilityElement(children: .contain)
    }
}

// A pop-up as the design has it: the choice in ink on a white control with a rule, not the system's grey one.
private struct PopupFace: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelsHidden()
            .pickerStyle(.menu)
            .buttonStyle(.borderless)
            .tint(Spinne.ink)
            .fixedSize()
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(height: 30)
            .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Spinne.rule))
    }
}

// A small action button, white with a rule.
private struct SettingsButton: View {
    let title: String
    var isDestructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isDestructive ? Spinne.danger : Spinne.ink)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Spinne.rule))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Containers

// The user's containers (LAD-27): as many as they like, each added, edited and removed here, and those of Zen or
// Firefox brought over with their sign-ins.
private struct ContainersPane: View {
    // The Firefox-family browsers on this Mac that have containers, and how many each has.
    @State private var sources: [(source: BrowserImport.Source, count: Int)] = []
    @State private var importing: String?
    @State private var progress = ""
    @State private var result: [String: BrowserImporter.ContainersOutcome] = [:]

    private var store: ContainerStore { .shared }
    private var window: WindowModel? { BrowserController.shared.frontWindow }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("A container keeps the sign-ins, cookies and site data of its tabs apart from all others, so you can use one site with several accounts side by side. Right-click New Tab in the sidebar to open a tab in one.")
                .font(.system(size: 13))
                .foregroundStyle(Spinne.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
                .padding(.bottom, 18)
            SettingsGroup(title: store.containers.isEmpty ? nil : "Your containers") {
                ForEach(store.containers) { container in
                    row(container)
                }
                HStack(spacing: 12) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Spinne.ink2)
                        .frame(width: 30, height: 30)
                        .background(Spinne.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                    Text(store.containers.isEmpty ? "You have no containers yet" : "Add another").font(.system(size: 14))
                        .foregroundStyle(store.containers.isEmpty ? AnyShapeStyle(Spinne.ink2) : AnyShapeStyle(Spinne.ink))
                    Spacer(minLength: 12)
                    SettingsButton(title: "Add Container…") {
                        window?.containerEditor = ContainerEditorRequest()
                    }
                    .accessibilityIdentifier("settings-add-container")
                }
                .padding(.horizontal, 18)
                .frame(height: 56)
            }
            if !sources.isEmpty {
                SettingsGroup(title: "From another browser") {
                    ForEach(sources, id: \.source.id) { entry in
                        SettingsRow(title: entry.source.name, detail: detail(for: entry)) {
                            if importing == entry.source.id {
                                ProgressView().controlSize(.small)
                            } else {
                                SettingsButton(title: "Bring Over") { bringOver(entry.source) }
                                    .disabled(importing != nil)
                                    .accessibilityIdentifier("settings-containers-bring-over")
                            }
                        }
                    }
                }
            }
        }
        .task {
            let found = await Task.detached(priority: .userInitiated) {
                BrowserImport.findSources().compactMap { source -> (source: BrowserImport.Source, count: Int)? in
                    let count = BrowserImport.readContainers(from: source).count
                    return count > 0 ? (source, count) : nil
                }
            }.value
            sources = found
        }
    }

    private func detail(for entry: (source: BrowserImport.Source, count: Int)) -> String {
        if importing == entry.source.id {
            return progress
        }
        if let outcome = result[entry.source.id] {
            return outcome.summary
        }
        return "\(entry.count == 1 ? "1 container" : "\(entry.count) containers"), with the sign-ins each one keeps. Quit \(entry.source.browser) first, so its newest sign-ins are read."
    }

    private func bringOver(_ source: BrowserImport.Source) {
        guard importing == nil else { return }
        importing = source.id
        progress = "Reading…"
        Task { @MainActor in
            let outcome = await BrowserImporter.importContainers(from: source) { progress = $0 }
            result[source.id] = outcome
            importing = nil
        }
    }

    private func row(_ container: TabContainer) -> some View {
        let count = store.tabCount(in: container.id)
        return HStack(spacing: 12) {
            ContainerBadge(color: container.color, icon: container.icon, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: container.name).font(.system(size: 14)).lineLimit(1)
                Text(count == 0 ? "No tabs open" : "\(count) \(count == 1 ? "tab" : "tabs") open")
                    .font(.system(size: 12)).foregroundStyle(Spinne.ink2)
            }
            Spacer(minLength: 12)
            SettingsButton(title: "New Tab") {
                window?.composeNewTab(inContainer: container.id)
            }
            .accessibilityIdentifier("settings-container-new-tab")
            SettingsButton(title: "Edit…") {
                window?.containerEditor = ContainerEditorRequest(container: container)
            }
            .accessibilityIdentifier("settings-container-edit")
            SettingsButton(title: "Remove…", isDestructive: true) {
                window?.containerPendingRemoval = container.id
            }
            .accessibilityIdentifier("settings-container-remove")
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: container.name))
        .accessibilityIdentifier("settings-container-row")
    }
}

// MARK: - The panes

private struct SettingsPaneView: View {
    let pane: SettingsPane
    @Environment(\.openWindow) private var openWindow

    // The engine's settings are read when the pane shows, and written as each changes.
    @State private var restores = LBSettings.restoresPreviousSession
    @State private var zoom = LBSettings.defaultZoom
    @State private var websiteScheme = LBSettings.websiteColorScheme
    @State private var gpc = LBSettings.globalPrivacyControl
    @State private var autoplay = LBSettings.autoplayPolicy
    @State private var blocks = LBSettings.contentBlockerEnabled
    @State private var lists = LBSettings.blockerLists
    @State private var listUpdates = LBSettings.filterListUpdatesEnabled
    @State private var backgroundNetworking = LBSettings.backgroundNetworkingEnabled
    @State private var asksCrashReports = LBSettings.asksToSendCrashReports
    @State private var higherQualityTranslation = LBSettings.translationPrefersHigherQuality
    @State private var discardMinutes = LBSettings.discardHiddenTabsAfterMinutes
    @State private var engine = LBCommandBarData.searchEngineName() ?? "Google"
    @State private var suggestions = LBCommandBarData.searchSuggestionsEnabled()
    @State private var isDefault = WelcomeModel.isDefaultBrowser

    private var layout: SidebarLayout { .shared }

    var body: some View {
        switch pane {
        case .general: general
        case .appearance: appearancePane
        case .tabsAndSpaces: tabsAndSpaces
        case .containers: ContainersPane()
        case .search: searchPane
        case .privacy: privacy
        case .adBlocking: adBlocking
        case .passwords: passwords
        case .sites: sites
        case .languages: languages
        case .advanced: advanced
        case .about: about
        }
    }

    // The engine's own page of that address, in a new tab: for about:settings, the page itself rather than this one.
    private func openPage(_ address: String) {
        guard let url = URL(string: address) else { return }
        if let window = BrowserController.shared.frontWindow {
            window.openNewTab(url: url)?.showsEnginePage = true
        } else {
            BrowserController.shared.activateOrOpenTab(with: url)
        }
    }

    // MARK: General

    private var general: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isDefault ? "Spinne is your default browser" : "Spinne isn’t your default browser").font(.system(size: 14))
                        Text("Links from Mail, Messages and other apps open \(isDefault ? "here" : "elsewhere").")
                            .font(.system(size: 12)).foregroundStyle(Spinne.ink2)
                    }
                    Spacer()
                    if isDefault {
                        Label("Default", systemImage: "checkmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Spinne.brandInk)
                    } else {
                        SettingsButton(title: "Make Default") {
                            WelcomeModel.makeDefaultBrowser()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { isDefault = WelcomeModel.isDefaultBrowser }
                        }
                        .accessibilityIdentifier("settings-make-default")
                    }
                }
                .padding(18)
            }
            SettingsGroup(title: "Starting up") {
                SettingsRow(title: "Spinne opens with") {
                    Picker("", selection: $restores) {
                        Text("The windows from last time").tag(true)
                        Text("A new window").tag(false)
                    }
                    .modifier(PopupFace())
                    .onChange(of: restores) { _, value in LBSettings.restoresPreviousSession = value }
                    .accessibilityIdentifier("settings-restore-session")
                }
            }
            SettingsGroup(title: "Bring things over") {
                SettingsRow(title: "Import from another browser…", detail: "Bookmarks, history, passwords and sign-ins.") {
                    SettingsButton(title: "Import…") {
                        guard let window = BrowserController.shared.frontWindow else { return }
                        window.isShowingImporter = true
                    }
                    .accessibilityIdentifier("settings-import")
                }
            }
        }
    }

    // MARK: Appearance

    private var appearancePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SettingsRow(title: "Appearance") {
                    // NB: Read from the one place that knows, so the theme picker's buttons and these agree.
                    Segments(options: [(AppearanceChoice.auto, "With my Mac"), (.light, "Light"), (.dark, "Dark")],
                        selection: Binding(get: { AppearanceState.shared.choice }, set: { $0.apply() }),
                        segmentID: { "settings-appearance-\($0.rawValue)" })
                        .accessibilityIdentifier("settings-appearance")
                }
                SettingsRow(title: "Sidebar") {
                    Segments(options: [(false, "Left"), (true, "Right")],
                        selection: Binding(get: { layout.isOnRight }, set: { layout.isOnRight = $0 }),
                        segmentID: { "settings-sidebar-side-\($0 ? "right" : "left")" })
                        .accessibilityIdentifier("settings-sidebar-side")
                }
                SettingsRow(title: "Compact mode", detail: "Hide the sidebar until the pointer reaches the window’s edge. ⌘S switches.") {
                    SettingsSwitch(title: "Compact mode", isOn: Binding(get: { layout.isCompact }, set: { layout.isCompact = $0 }))
                        .accessibilityIdentifier("settings-compact")
                }
                SettingsRow(title: "The page", detail: "A card leaves a thin frame of your Space’s colour around every page.") {
                    Segments(options: [(false, "In a card"), (true, "Edge to edge")],
                        selection: Binding(get: { layout.isPageEdgeToEdge }, set: { layout.isPageEdgeToEdge = $0 }),
                        segmentID: { "settings-page-style-\($0 ? "edge" : "card")" })
                        .accessibilityIdentifier("settings-page-style")
                }
            }
            SettingsGroup(title: "Websites") {
                SettingsRow(title: "Websites look", detail: "For sites that offer both a light and a dark look.") {
                    Segments(options: [(0, "As Spinne"), (1, "Light"), (2, "Dark")], selection: $websiteScheme,
                        segmentID: { "settings-website-scheme-\(["spinne", "light", "dark"][$0])" })
                        .onChange(of: websiteScheme) { _, value in LBSettings.websiteColorScheme = value }
                        .accessibilityIdentifier("settings-website-scheme")
                }
                SettingsRow(title: "Page zoom") {
                    Picker("", selection: $zoom) {
                        ForEach([0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2], id: \.self) { value in
                            Text("\(Int((value * 100).rounded()))%").tag(value)
                        }
                    }
                    .modifier(PopupFace())
                    .onChange(of: zoom) { _, value in LBSettings.defaultZoom = value }
                    .accessibilityIdentifier("settings-zoom")
                }
            }
        }
    }

    // MARK: Tabs & Spaces

    private var tabsAndSpaces: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let window = BrowserController.shared.frontWindow, !window.isPrivate {
                SettingsGroup(title: "Spaces") {
                    ForEach(window.spaces) { space in
                        HStack(spacing: 12) {
                            SpaceIconView(icon: space.icon, fallback: String(space.name.prefix(1)).uppercased(), size: 12)
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(space.theme.color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(space.name).font(.system(size: 14))
                                Text("\(window.tabs(inSpace: space.id).count) \(window.tabs(inSpace: space.id).count == 1 ? "tab" : "tabs")\(space.keepsSitesApart ? " · its own sign-ins" : "")")
                                    .font(.system(size: 12)).foregroundStyle(Spinne.ink2)
                            }
                            Spacer()
                            SettingsButton(title: "Edit…") {
                                window.editingSpaceID = space.id
                            }
                            .accessibilityIdentifier("settings-edit-space")
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 56)
                    }
                }
            }
            SettingsGroup(title: "Tabs") {
                SettingsRow(title: "Let unused tabs sleep after", detail: "A tab you haven’t looked at gives back its memory, and reloads when you come back.") {
                    Picker("", selection: $discardMinutes) {
                        Text("30 minutes").tag(30)
                        Text("1 hour").tag(60)
                        Text("2 hours").tag(120)
                        Text("4 hours").tag(240)
                        Text("Never").tag(0)
                    }
                    .modifier(PopupFace())
                    .onChange(of: discardMinutes) { _, value in LBSettings.discardHiddenTabsAfterMinutes = value }
                    .accessibilityIdentifier("settings-tab-sleep")
                }
            }
        }
    }

    // MARK: Search

    private var searchPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: "Search with") {
                ForEach(LBCommandBarData.searchEngineNames(), id: \.self) { name in
                    Button { engine = name } label: {
                        HStack {
                            Text(name).font(.system(size: 14))
                            Spacer()
                            if engine == name {
                                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Spinne.brandInk)
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(engine == name ? .isSelected : [])
                    .accessibilityIdentifier("settings-search-engine")
                }
            }
            SettingsGroup {
                SettingsRow(title: "Show suggestions as you type", detail: "What you type in the address field is sent to \(engine) for them.") {
                    SettingsSwitch(title: "Show suggestions as you type", isOn: $suggestions)
                        .accessibilityIdentifier("settings-search-suggestions")
                }
            }
        }
        .onChange(of: engine) { _, value in LBCommandBarData.setSearchEngineNamed(value, suggestions: suggestions) }
        .onChange(of: suggestions) { _, value in LBCommandBarData.setSearchEngineNamed(engine, suggestions: value) }
    }

    // MARK: Privacy

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SettingsRow(title: "Ask sites not to sell or share my data", detail: "Sends Global Privacy Control with every request.") {
                    SettingsSwitch(title: "Ask sites not to sell or share my data", isOn: $gpc)
                        .onChange(of: gpc) { _, value in LBSettings.globalPrivacyControl = value }
                        .accessibilityIdentifier("settings-gpc")
                }
                SettingsRow(title: "Block ads and trackers", detail: "Choose the lists in Ad Blocking.") {
                    SettingsSwitch(title: "Block ads and trackers", isOn: $blocks)
                        .onChange(of: blocks) { _, value in LBSettings.contentBlockerEnabled = value }
                }
            }
            SettingsGroup(title: "Private windows") {
                SettingsRow(title: "Private windows forget everything when they close", detail: "Cookies, history and what you type stay out of Spinne.") {
                    Text("⇧⌘N").font(.system(size: 13, weight: .medium)).foregroundStyle(Spinne.ink2)
                }
            }
            SettingsGroup(title: "Browsing data") {
                SettingsRow(title: "Clear browsing data…", detail: "History, cookies and cached pages.") {
                    SettingsButton(title: "Clear…", isDestructive: true) { openPage("about:settings#clearBrowsingData") }
                        .accessibilityIdentifier("settings-clear-data")
                }
            }
        }
    }

    // MARK: Ad Blocking

    private var adBlocking: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SettingsRow(title: "Block ads and trackers", detail: "Pages are checked against the lists below, on this Mac, before they load.") {
                    SettingsSwitch(title: "Block ads and trackers", isOn: $blocks)
                        .onChange(of: blocks) { _, value in LBSettings.contentBlockerEnabled = value }
                        .accessibilityIdentifier("settings-block-ads")
                }
                SettingsRow(title: "Keep the lists up to date", detail: "Fetches new versions of the lists from time to time.") {
                    SettingsSwitch(title: "Keep the lists up to date", isOn: $listUpdates)
                        .onChange(of: listUpdates) { _, value in LBSettings.filterListUpdatesEnabled = value }
                        .accessibilityIdentifier("settings-list-updates")
                }
            }
            if !lists.isEmpty {
                SettingsGroup(title: "Lists") {
                    ForEach(lists, id: \.identifier) { list in
                        SettingsRow(title: list.name, detail: list.detail.isEmpty ? nil : list.detail) {
                            SettingsSwitch(title: list.name, isOn: Binding(get: { list.enabled }, set: { value in
                                LBSettings.setBlockerList(list.identifier, enabled: value)
                                lists = LBSettings.blockerLists
                            }))
                            .accessibilityIdentifier("settings-blocker-list")
                        }
                        .opacity(blocks ? 1 : 0.5)
                    }
                }
            }
        }
    }

    // MARK: Passwords

    private var passwords: some View {
        SettingsGroup {
            SettingsRow(title: "Saved passwords", detail: "Kept in your macOS Keychain, and filled in on the sites they belong to.") {
                SettingsButton(title: "Open Passwords…") { openWindow(id: "passwords") }
                    .accessibilityIdentifier("settings-open-passwords")
            }
        }
    }

    // MARK: Sites

    private var sites: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: "Sites may ask to use") {
                ForEach([("camera", "Your camera"), ("microphone", "Your microphone"), ("geolocation", "Your location"), ("notifications", "Notifications")], id: \.0) { permission in
                    SettingsRow(title: permission.1, detail: "Off blocks every site from asking.") {
                        SettingsSwitch(title: permission.1, isOn: Binding(
                            get: { LBSettings.sitesMayAsk(for: permission.0) },
                            set: { LBSettings.setSitesMayAsk($0, for: permission.0) }))
                            .accessibilityIdentifier("settings-permission-\(permission.0)")
                    }
                }
            }
            SettingsGroup(title: "Media") {
                SettingsRow(title: "Autoplay") {
                    Picker("", selection: $autoplay) {
                        Text("Allow sound and video").tag(0)
                        Text("Block sound").tag(1)
                        Text("Block sound and video").tag(2)
                    }
                    .modifier(PopupFace())
                    .onChange(of: autoplay) { _, value in LBSettings.autoplayPolicy = value }
                    .accessibilityIdentifier("settings-autoplay")
                }
            }
        }
    }

    // MARK: Languages

    private var languages: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: "Languages pages are asked for, in order") {
                ForEach(Array(LBSettings.languages.enumerated()), id: \.offset) { index, code in
                    HStack {
                        Text("\(index + 1)").font(.system(size: 12, weight: .semibold)).foregroundStyle(Spinne.ink3).frame(width: 18)
                        Text(Locale.current.localizedString(forIdentifier: code) ?? code).font(.system(size: 14))
                        Spacer()
                        Text(code).font(.system(size: 12)).foregroundStyle(Spinne.ink2)
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                }
                SettingsRow(title: "Change the languages…") {
                    SettingsButton(title: "Edit…") { openPage("about:settings") }
                }
            }
            SettingsGroup(title: "Translation") {
                SettingsRow(title: "Prefer higher-quality translation", detail: "Larger language models, downloaded once.") {
                    SettingsSwitch(title: "Prefer higher-quality translation", isOn: $higherQualityTranslation)
                        .onChange(of: higherQualityTranslation) { _, value in LBSettings.translationPrefersHigherQuality = value }
                        .accessibilityIdentifier("settings-translation-quality")
                }
            }
        }
    }

    // MARK: Advanced

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SettingsRow(title: "Ask before sending crash reports", detail: "Off never sends one.") {
                    SettingsSwitch(title: "Ask before sending crash reports", isOn: $asksCrashReports)
                        .onChange(of: asksCrashReports) { _, value in LBSettings.asksToSendCrashReports = value }
                        .accessibilityIdentifier("settings-crash-reports")
                }
                SettingsRow(title: "Background network requests", detail: "Lets Spinne fetch list updates and the like on its own.") {
                    SettingsSwitch(title: "Background network requests", isOn: $backgroundNetworking)
                        .onChange(of: backgroundNetworking) { _, value in LBSettings.backgroundNetworkingEnabled = value }
                        .accessibilityIdentifier("settings-background-networking")
                }
            }
            SettingsGroup(title: "More") {
                SettingsRow(title: "Every setting", detail: "DNS, processes and the engine’s own options, on the full settings page.") {
                    SettingsButton(title: "Open…") { openPage("about:settings") }
                        .accessibilityIdentifier("settings-open-all")
                }
            }
        }
    }

    // MARK: About

    private var about: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                HStack(spacing: 18) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Spinne").font(.system(size: 22, weight: .bold))
                        Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")")
                            .font(.system(size: 13)).foregroundStyle(Spinne.ink2)
                            .accessibilityIdentifier("settings-version")
                        Text("A browser built on the Ladybird engine.").font(.system(size: 13)).foregroundStyle(Spinne.ink2)
                    }
                    Spacer()
                }
                .padding(20)
            }
            SettingsGroup {
                SettingsRow(title: "Version details") {
                    SettingsButton(title: "Show") { openPage("about:version") }
                }
                SettingsRow(title: "Licenses") {
                    SettingsButton(title: "Show") { openPage("about:licenses") }
                }
            }
        }
    }
}
