/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import UniformTypeIdentifiers
import LadybirdBridge
import Observation
import SwiftUI

// One browser window's tabs, in the order the sidebar lists them, and which of them the window shows.
@Observable
@MainActor
final class WindowModel {
    private(set) var tabs: [TabModel] = []
    private(set) var selectedTabID: UInt64? {
        didSet {
            // A <select>'s dropdown belongs to the page it opened over, and closes when the page isn't shown.
            // Only the tab on display is full screen: showing another ends it.
            if oldValue != selectedTabID, fullscreenTabID != nil {
                exitPageFullscreen(byUser: true)
            }
            guard oldValue != selectedTabID, let oldValue, let previous = tabs.first(where: { $0.id == oldValue }) else { return }
            // The command bar lists tabs by when they were last shown (LAD-58).
            previous.lastShownAt = Date()
            previous.closeSelectDropdown(itemID: nil, reason: "tab hidden")
        }
    }
    // MARK: Full screen (LAD-39)

    // The tab whose page made the window full screen, as the Qt frontend's FullscreenMode. The window comes back as it
    // was: one the user had made full screen stays so.
    private(set) var fullscreenTabID: UInt64? {
        didSet { updateWindowButtons() }
    }
    private var windowWasFullScreenBeforePage = false
    var isPageFullscreen: Bool { fullscreenTabID != nil }
    // Counts the times the notice of full screen or of a locked pointer is to show again.
    private(set) var accessNoticeCount = 0

    func enterPageFullscreen(_ tab: TabModel) {
        // NB: Only the tab on display goes full screen. A request from another tab came after the user moved on.
        guard tab.id == selectedTabID, let nsWindow else {
            tab.denyFullscreen()
            return
        }
        // Another request from the tab that holds full screen, as from another of its frames.
        if fullscreenTabID == tab.id {
            if nsWindow.styleMask.contains(.fullScreen) {
                windowDidEnterFullScreen()
            }
            return
        }
        if fullscreenTabID != nil {
            exitPageFullscreen(byUser: true)
        }
        fullscreenTabID = tab.id
        windowWasFullScreenBeforePage = nsWindow.styleMask.contains(.fullScreen)
        if windowWasFullScreenBeforePage {
            windowDidEnterFullScreen()
        } else {
            nsWindow.toggleFullScreen(nil)
        }
    }

    // The page is told once the window is full screen, so it lays out at the screen's size.
    // Whether the window fills the screen, where it has no close, minimize and zoom buttons over the sidebar.
    private(set) var isWindowFullScreen = false

    // Whether the window's buttons are over the sidebar's top row now, which then leaves them room (LAD-66).
    var windowButtonsOverSidebar: Bool {
        !isWindowFullScreen && !SidebarLayout.shared.isOnRight && !(usesCompactSidebar && !isSidebarPeeking)
    }

    func windowDidEnterFullScreen() {
        isWindowFullScreen = true
        updateWindowButtons()
        guard let id = fullscreenTabID, let tab = tabs.first(where: { $0.id == id }) else { return }
        tab.setIsFullscreen(true)
        accessNoticeCount += 1
    }

    // The page left full screen (as on Escape), or the user did (byUser), as with the window's button or another tab.
    func exitPageFullscreen(byUser: Bool, requestingTab: TabModel? = nil) {
        guard let id = fullscreenTabID else { return }
        if let requestingTab, requestingTab.id != id { return }
        fullscreenTabID = nil
        if let tab = tabs.first(where: { $0.id == id }) {
            if byUser {
                tab.exitFullscreen()
            }
            tab.setIsFullscreen(false)
        }
        if !windowWasFullScreenBeforePage, let nsWindow, nsWindow.styleMask.contains(.fullScreen) {
            nsWindow.toggleFullScreen(nil)
        }
    }

    func windowDidExitFullScreen() {
        isWindowFullScreen = false
        updateWindowButtons()
        // NB: The page is let go of first above, so the window leaving full screen for it ends nothing a second time.
        if fullscreenTabID != nil {
            windowWasFullScreenBeforePage = true
            exitPageFullscreen(byUser: true)
        }
    }

    // A private window holds only private tabs, and opens only private ones. Set before it has any tab.
    var isPrivate = false
    // A popup's window shows only its page, under a strip with the site, and is as small as the page asks.
    var isPopup = false
    static let popupStripHeight: CGFloat = 28

    // The address field is open to type the URL of a new tab into, as after ⌘T. Return opens the tab; leaving the
    // field without doing so opens nothing.
    var isComposingNewTab = false {
        didSet {
            if !isComposingNewTab {
                startTab = nil
                composingContainerID = nil
            }
        }
    }
    // The container of the user's the new tab being composed opens in (LAD-27), chosen from New Tab's menu; nil for
    // the active Space's own.
    var composingContainerID: String?
    // The new tab page a new window opened with, which takes what is typed while the address field is still open for it.
    private weak var startTab: TabModel?
    // The command bar (LAD-55): one box over the page to type an address, a search, an open tab's name or a command
    // into. It opens for a new tab (⌘T) or for the tab shown (⌘L), and is nil while closed.
    enum CommandBarTarget {
        case newTab
        case currentTab
    }
    private(set) var commandBarTarget: CommandBarTarget?
    // The card to import from another browser (LAD-20) is open.
    var isShowingImporter = false
    // Whether BrowserController has taken this window in, once.
    @ObservationIgnored var isRegistered = false
    // Counts the requests to open the bar, which starts it over even while it is open.
    private(set) var commandBarRequests = 0
    // Counts the clicks outside the open bar, which the bar closes on, keeping what was typed as Escape does.
    private(set) var commandBarClicksOutside = 0
    // What was typed into the bar for a new tab when it closed without going anywhere, which the next ⌘T brings
    // back for a while (LAD-58), as Zen's and Search's bars do.
    @ObservationIgnored var commandBarDraft: (text: String, savedAt: Date)?

    // The AppKit window this model's view is in, once it is on screen.
    weak var nsWindow: NSWindow? {
        didSet {
            if oldValue == nil, nsWindow != nil {
                giveKeyboardToPageAtOpen()
                stepAsideSoon()
            }
            applyPendingPlacement()
            applyPendingSessionGeometry()
            // NB: Once the window is on screen, so a window that is never moved still comes back where it was.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.recordGeometry() }
            }
        }
    }
    // The window a new window was opened from, whose Spaces and size it starts with.
    @ObservationIgnored weak var openedFrom: WindowModel? {
        didSet { stepAsideSoon() }
    }
    @ObservationIgnored private var hasSteppedAside = false
    // A window brought back where it was keeps that frame.
    @ObservationIgnored private var keepsOwnFrame = false

    private func stepAsideSoon() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.stepAsideFromOtherWindows() }
        }
    }

    // A new window is the size of the window it was opened from, a step down and to the right of it: SwiftUI opens it
    // at a size of its own choosing, at times a small one, or exactly over the one in front, which then looks
    // replaced. It stays where it is put if the step would take it off its screen.
    private func stepAsideFromOtherWindows() {
        guard !hasSteppedAside, let nsWindow, !isPopup, !keepsOwnFrame, pendingSessionGeometry == nil, pendingPlacement == nil,
            !nsWindow.styleMask.contains(.fullScreen) else { return }
        let others = BrowserController.shared.allWindows.compactMap { $0 === self ? nil : $0.nsWindow }.filter(\.isVisible)
        var frame = nsWindow.frame
        if let source = openedFrom?.nsWindow, source !== nsWindow, source.isVisible, !source.styleMask.contains(.fullScreen), !source.isMiniaturized {
            frame = source.frame
        } else if openedFrom != nil || others.isEmpty {
            return
        }
        hasSteppedAside = true
        let visible = (NSScreen.screens.first { $0.frame.intersects(frame) } ?? nsWindow.screen ?? NSScreen.main)?.visibleFrame
        func isTaken(_ frame: NSRect) -> Bool {
            others.contains { abs($0.frame.minX - frame.minX) < 2 && abs($0.frame.maxY - frame.maxY) < 2 }
        }
        // Down and to the right, or up and to the left where the screen's edge is in the way.
        // NB: A window as large as its screen has nowhere to step to, and stays over the other.
        if isTaken(frame), let visible {
            for step in [CGVector(dx: 26, dy: -26), CGVector(dx: -26, dy: 26)] {
                var stepped = frame
                var found = false
                for _ in 0..<12 {
                    stepped = stepped.offsetBy(dx: step.dx, dy: step.dy)
                    guard visible.contains(stepped) else { break }
                    if !isTaken(stepped) {
                        found = true
                        break
                    }
                }
                if found {
                    frame = stepped
                    break
                }
            }
        }
        if frame != nsWindow.frame {
            nsWindow.setFrame(frame, display: true)
        }
    }

    // Where a popup asked for its window to go, until the window is on screen.
    var pendingPlacement: LBWindowPlacement? {
        didSet { applyPendingPlacement() }
    }

    // Pages that ask whether to leave them (beforeunload). The window asks the user about the first, one at a time.
    struct BeforeUnloadPrompt: Identifiable {
        let id = UUID()
        let tabID: UInt64
        let answer: (Bool) -> Void
    }
    private(set) var beforeUnloadPrompts: [BeforeUnloadPrompt] = []
    var beforeUnloadPrompt: BeforeUnloadPrompt? { beforeUnloadPrompts.first }
    // Whether the window is asking its pages if it may close.
    private(set) var isCheckingClose = false

    // The window's ID in the session store (LBSession), which keeps its tabs for the next launch. 0 until it has a tab,
    // and for a private window, which the store never keeps.
    private(set) var sessionWindowID: Int64 = 0
    // The frame a restored window comes back with, until the window is on screen.
    private var pendingSessionGeometry: LBSessionGeometry?
    // The windows the last run left open when it ended unexpectedly, which this window offers to restore.
    var unexpectedlyClosedUnitIDs: [Int64] = []

    // The window's Spaces (LAD-47): named sets of tabs, of which the sidebar lists one. A private window has one only.
    private(set) var spaces: [Space]
    // NB: The theme picker is for the Space shown, so it closes, keeping the theme, when another shows.
    private(set) var activeSpaceID: String {
        didSet {
            if let editing = editingThemeSpaceID, editing != activeSpaceID {
                finishEditingTheme()
            }
        }
    }
    // The tab each Space showed last, which shows again when the user comes back to it.
    private var lastShownInSpace: [String: UInt64] = [:]
    // The Space whose editor is open, and the Space the user asked to delete, until they confirm.
    // NB: The editor is in the sidebar, as New Space's setup is (LAD-68), so the window shows the Space being edited.
    var editingSpaceID: String? {
        didSet {
            if editingSpaceID != nil, editingSpaceID != oldValue { spaceEditorSession += 1 }
            if let editingSpaceID, editingSpaceID != activeSpaceID, spaces.contains(where: { $0.id == editingSpaceID }) {
                switchToSpace(editingSpaceID, composingIfEmpty: false)
            }
            holdsSidebarOutDidChange()
        }
    }
    // Each opening of the Space editor, which starts its draft afresh from the Space as saved: what was picked before a
    // Cancel is never shown again.
    private(set) var spaceEditorSession = 0
    // The folders of the Spaces' lists (LAD-51), and the one whose name is being edited.
    var folders: [TabFolder] = []
    var renamingFolderID: String?
    // The tabs shown side by side (LAD-53).
    var splits: [TabSplit] = []
    var spacePendingDeletion: String?

    init() {
        let personal = Space.personal()
        spaces = [personal]
        activeSpaceID = personal.id
    }

    var activeSpace: Space { spaces.first { $0.id == activeSpaceID } ?? spaces[0] }

    // The pinned tiles come first in the list, in the grid's order, shared by every Space; the tabs of the Spaces' lists
    // follow. The sidebar's list shows the active Space's.
    var pinnedTabs: [TabModel] { Array(tabs.prefix { $0.isPinned }) }
    var listTabs: [TabModel] { tabs.filter { !$0.isPinned && $0.spaceID == activeSpaceID } }
    var pinnedCount: Int { tabs.prefix { $0.isPinned }.count }
    // What ⌘1–9 and ⌃Tab go through: the tiles, then the active Space's list.
    var visibleTabs: [TabModel] { pinnedTabs + listTabs }
    // The tab of the list shown last, which shows again when a tile is closed.
    private var lastListTabID: UInt64?

    func tabs(inSpace spaceID: String) -> [TabModel] {
        tabs.filter { !$0.isPinned && $0.spaceID == spaceID }
    }

    var selectedTab: TabModel? {
        guard let selectedTabID else { return nil }
        return tabs.first { $0.id == selectedTabID }
    }

    func contains(viewID: UInt64) -> Bool {
        tabs.contains { $0.id == viewID }
    }

    // MARK: Opening tabs

    // Opens the command bar, to type a new tab's address or search into.
    func composeNewTab() {
        // NB: A plain new tab, even while one was being composed for a container.
        composingContainerID = nil
        isComposingNewTab = true
        commandBarTarget = .newTab
        commandBarRequests += 1
    }

    // Opens the command bar on the current tab's address, to type over it.
    func focusAddressField() {
        isComposingNewTab = false
        commandBarTarget = selectedTab == nil ? .newTab : .currentTab
        commandBarRequests += 1
    }

    // Closes the command bar, having done what was chosen or nothing, and gives the keyboard back to the page. A new
    // tab is still being composed if the keyboard went to the sidebar's address field instead.
    // NB: The bar closes itself for this, as only it knows what was typed and whether that is a draft to keep.
    func clickedOutsideCommandBar() {
        commandBarClicksOutside += 1
    }

    func closeCommandBar(focusingPage: Bool = true, keepsComposing: Bool = false) {
        guard commandBarTarget != nil else { return }
        commandBarTarget = nil
        if !keepsComposing {
            isComposingNewTab = false
        }
        addressIsFocused = false
        if focusingPage {
            focusPage()
        }
    }

    // MARK: Compact mode (LAD-49)

    // Whether the sidebar has slid out over the page, in compact mode.
    private(set) var isSidebarPeeking = false {
        didSet { updateWindowButtons() }
    }
    // What keeps the sidebar out: the pointer over it or at the window's edge, the keyboard in its address field.
    var sidebarIsHovered = false { didSet { sidebarMayHide() } }
    var edgeIsHovered = false {
        didSet {
            if edgeIsHovered { peekSidebar() } else { sidebarMayHide() }
        }
    }
    var addressIsFocused = false { didSet { sidebarMayHide() } }
    @ObservationIgnored private var sidebarHideWork: DispatchWorkItem?

    // The sidebar is out of the way, in compact mode, unless it peeks.
    var usesCompactSidebar: Bool { SidebarLayout.shared.isCompact && !isPopup && !isPageFullscreen }

    func peekSidebar() {
        sidebarHideWork?.cancel()
        sidebarHideWork = nil
        guard usesCompactSidebar, !isSidebarPeeking else { return }
        isSidebarPeeking = true
    }

    // The sidebar slides back after a moment once nothing keeps it out, so it doesn't flicker as the pointer passes.
    func sidebarMayHide() {
        sidebarHideWork?.cancel()
        guard isSidebarPeeking else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.sidebarIsHovered || self.edgeIsHovered || self.addressIsFocused || self.holdsSidebarOut {
                    return
                }
                // A menu from the sidebar keeps it out until the menu closes.
                if SidebarLayout.shared.menuIsOpen {
                    self.sidebarMayHide()
                    return
                }
                self.isSidebarPeeking = false
            }
        }
        sidebarHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    // A Space being set up in the sidebar, or a theme being picked beside it, keeps the sidebar out, even with the pointer
    // over the theme picker, which is outside it. It may go once they close.
    var holdsSidebarOut: Bool { creatingSpaceID != nil || editingThemeSpaceID != nil || editingSpaceID != nil }

    private func holdsSidebarOutDidChange() {
        if holdsSidebarOut { peekSidebar() } else { sidebarMayHide() }
    }

    func compactModeDidChange() {
        sidebarHideWork?.cancel()
        isSidebarPeeking = false
        updateWindowButtons()
    }

    // The window's close, minimize and zoom buttons sit over the sidebar, so they go with it, and come back with it when
    // the pointer reaches the window's corner.
    func updateWindowButtons() {
        guard let nsWindow else { return }
        // NB: With the sidebar on the right, the buttons are over the window's own strip, so they stay.
        // NB: Nor in full screen, where they are on the bar that comes down with the menu bar, not over the sidebar:
        //     hidden there, compact mode left no way to the window's buttons at all.
        let isFullScreen = isWindowFullScreen || nsWindow.styleMask.contains(.fullScreen)
        let hidden = usesCompactSidebar && !isSidebarPeeking && !SidebarLayout.shared.isOnRight && !isFullScreen
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            nsWindow.standardWindowButton(kind)?.isHidden = hidden
        }
        positionWindowButtons()
    }

    // The height of the sidebar's top row, whose middle the window's buttons are on, as in Zen and Arc, rather than
    // tight against the window's top edge where AppKit puts them.
    static let topRowHeight: CGFloat = 40

    // Puts the window's buttons in the middle of the top row, a little in from the edge. AppKit lays the title bar out
    // again as the window resizes or changes state, so this follows each of those.
    func positionWindowButtons() {
        guard let nsWindow, !isPopup, !nsWindow.styleMask.contains(.fullScreen),
            let close = nsWindow.standardWindowButton(.closeButton), let titlebar = close.superview,
            let container = titlebar.superview else { return }
        let height = Self.topRowHeight
        if container.frame.height != height {
            container.frame = NSRect(x: 0, y: nsWindow.frame.height - height, width: nsWindow.frame.width, height: height)
        }
        for (index, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            // NB: Each in the middle of its own superview, which for zoom may not be close's.
            guard let button = nsWindow.standardWindowButton(kind), let superview = button.superview else { continue }
            let middle = superview === titlebar ? titlebar.frame.height : min(superview.frame.height, height)
            let origin = NSPoint(x: 14 + CGFloat(index) * 20, y: ((middle - button.frame.height) / 2).rounded())
            if button.frame.origin != origin {
                button.setFrameOrigin(origin)
            }
        }
    }

    // Opens what was typed into the address field after ⌘T in a new tab, in front. False if it isn't a URL or search.
    func openNewTab(userInput: String) -> Bool {
        // In the container the user chose for it (LAD-27), here: not where its site's rule says, which is for tabs
        // that didn't say, nor in the start page's tab, which is in another.
        if let container = composingContainer {
            guard let tab = TabModel(isPrivate: false, container: container.id) else { return false }
            guard tab.load(userInput: userInput) else {
                tab.close()
                return false
            }
            insert(tab, after: selectedTab, activate: true)
            isComposingNewTab = false
            return true
        }
        // A site whose rule names a Space of another window opens there, which comes forward.
        if !isPrivate, let site = SiteRules.site(ofUserInput: userInput), space(forSiteRuleOf: site) == nil,
            let other = BrowserController.shared.windowWithSpace(forSiteRuleOf: site), other !== self {
            BrowserController.log("typed address goes to another window's Space: site \(site)")
            guard other.openNewTab(userInput: userInput) else { return false }
            isComposingNewTab = false
            other.nsWindow?.makeKeyAndOrderFront(nil)
            return true
        }
        // A site with a rule opens in its Space (LAD-27), which the window shows.
        if let site = SiteRules.site(ofUserInput: userInput), let space = space(forSiteRuleOf: site), space.id != activeSpaceID {
            switchToSpace(space.id, composingIfEmpty: false)
            guard let tab = TabModel(isPrivate: isPrivate, container: containerOfActiveSpace) else { return false }
            guard tab.load(userInput: userInput) else {
                tab.close()
                return false
            }
            insert(tab, after: tabs.last, activate: true, joinsFolder: false)
            isComposingNewTab = false
            return true
        }
        if let startTab, startTab.id == selectedTabID, contains(viewID: startTab.id) {
            guard startTab.load(userInput: userInput) else { return false }
            isComposingNewTab = false
            return true
        }
        guard let tab = TabModel(isPrivate: isPrivate, container: containerOfActiveSpace) else { return false }
        guard tab.load(userInput: userInput) else {
            tab.close()
            return false
        }
        insert(tab, after: selectedTab, activate: true)
        isComposingNewTab = false
        return true
    }

    // The Space of the window that a site's rule names, if the window has it. Never in a private window, which has none.
    func space(forSiteRuleOf site: String) -> Space? {
        guard !isPrivate, let rule = SiteRules.shared.rule(for: site) else { return nil }
        return spaces.first { SiteRules.rule(rule, names: $0) }
    }

    // Opens a link in a Space of the window, which the window shows, in that Space's container if it has one.
    func openURL(_ url: URL, inSpace spaceID: String) {
        guard spaces.contains(where: { $0.id == spaceID }) else { return }
        if spaceID != activeSpaceID {
            switchToSpace(spaceID, composingIfEmpty: false)
        }
        openNewTab(url: url)
    }

    // Opens a link from another app: in its site's Space if it has a rule, shown, or else in the active Space.
    func openExternalURL(_ url: URL) {
        let site = SiteRules.site(of: url)
        BrowserController.log("external link: site \(site ?? "none"), rule \(site.flatMap { SiteRules.shared.rule(for: $0) } != nil), space \(site.flatMap { space(forSiteRuleOf: $0)?.name } ?? "none"), active \(activeSpace.name), of \(spaces.count) Spaces (\(spaces.filter { $0.containerID != nil }.count) separate), windows \(BrowserController.shared.allWindows.count)")
        if let site = SiteRules.site(of: url), let space = space(forSiteRuleOf: site), space.id != activeSpaceID {
            switchToSpace(space.id, composingIfEmpty: false)
        }
        openNewTab(url: url)
    }

    // Opens a new tab with the URL at the end of the list, in front or behind.
    @discardableResult
    func openNewTab(url: URL, activate: Bool = true, inContainer containerID: String? = nil) -> TabModel? {
        // NB: Only a container the user still has; else the active Space's own, as ever.
        let container = isPrivate ? nil : (ContainerStore.shared.has(containerID) ? containerID : containerOfActiveSpace)
        guard let tab = TabModel(isPrivate: isPrivate, container: container) else { return nil }
        if let selectedTab {
            tab.matchViewport(of: selectedTab)
        }
        tab.load(url)
        insert(tab, after: tabs.last, activate: activate, joinsFolder: false)
        return tab
    }

    // Puts a tab in the list after another (or at the end), and shows it if asked. A tab opened behind the current
    // one loads without taking the window or the keyboard. One that joins the folder of the tab before it, as a tab a
    // page opens does, goes in that tab's folder.
    func insert(_ tab: TabModel, after previous: TabModel?, activate: Bool, joinsFolder: Bool = true) {
        // NB: A private tab in a normal window, or the reverse, would mix the two sessions in one window.
        guard tab.isPrivate == isPrivate else {
            assertionFailure("A tab went in a window of the other kind")
            BrowserController.shared.openWindow(with: [tab], isPrivate: tab.isPrivate)
            return
        }
        if !activate, let selectedTab {
            tab.matchViewport(of: selectedTab)
        }
        tab.onActivateRequest = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.select(tab)
        }
        // A link of the page can open in the window's other Spaces (LAD-27).
        tab.bridgeTab?.linkMenuSpaces = { [weak self, weak tab] in
            MainActor.assumeIsolated {
                guard let self, let tab, !self.isPrivate else { return [] }
                return self.spaces.filter { $0.id != tab.spaceID }.map { [$0.id, $0.name] }
            }
        }
        tab.bridgeTab?.onOpenLinkInSpace = { [weak self] spaceID, url in
            MainActor.assumeIsolated { self?.openURL(url, inSpace: spaceID) }
        }
        // And in the user's containers (LAD-27), but the tab's own: its links open there already.
        tab.bridgeTab?.linkMenuContainers = { [weak self, weak tab] in
            MainActor.assumeIsolated {
                guard let self, let tab, !self.isPrivate else { return [] }
                return ContainerStore.shared.containers.filter { $0.id != tab.containerID }.map { container in
                    container.menuImage.map { [container.id, container.name, $0] as [Any] } ?? [container.id, container.name]
                }
            }
        }
        tab.bridgeTab?.onOpenLinkInContainer = { [weak self, weak tab] containerID, url in
            MainActor.assumeIsolated {
                guard let self, let tab, let opened = TabModel(isPrivate: false, container: containerID), ContainerStore.shared.has(containerID) else { return }
                // NB: After the tab, in its folder, behind it, as Open Link in New Tab.
                opened.matchViewport(of: tab)
                opened.load(url)
                self.insert(opened, after: tab, activate: false)
            }
        }
        tab.onCloseRequest = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.close(tab)
        }
        tab.onFullscreenRequest = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.enterPageFullscreen(tab)
        }
        tab.onExitFullscreenRequest = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.exitPageFullscreen(byUser: false, requestingTab: tab)
        }
        tab.onPointerLockChange = { [weak self] in
            self?.accessNoticeCount += 1
        }
        tab.onFilePickerRequest = { [weak self, weak tab] allowsMultipleFiles, types in
            guard let self, let tab else { return }
            self.showFilePicker(for: tab, allowsMultipleFiles: allowsMultipleFiles, typeIdentifiers: types)
        }
        tab.onColorPickerRequest = { [weak self, weak tab] color in
            guard let self, let tab else { return }
            self.showColorPicker(for: tab, color: color)
        }
        tab.onBeforeUnloadRequest = { [weak self, weak tab] answer in
            guard let self, let tab, self.contains(viewID: tab.id) else {
                answer(true)
                return
            }
            // NB: The user sees the page that asks.
            self.select(tab)
            self.beforeUnloadPrompts.append(BeforeUnloadPrompt(tabID: tab.id, answer: answer))
        }

        // A tab of the list goes in the Space of the tab that opened it, or else in the active one.
        if !tab.isPinned, !spaces.contains(where: { $0.id == tab.spaceID }) {
            tab.spaceID = previous.flatMap { $0.isPinned ? nil : $0.spaceID } ?? activeSpaceID
        }
        // But only a Space with the tab's container takes it, as from another window: its pages can't leave theirs.
        // A tab of one of the user's containers (LAD-27) is at home in any Space.
        if !tab.isPinned, !isPrivate, !canHold(tab, inSpace: tab.spaceID) {
            tab.spaceID = space(forContainer: tab.containerID)
        }
        dropUnknownFolder(of: tab)
        // A tab opened from a tab in a folder goes after it, so in its folder too.
        if joinsFolder, !tab.isPinned, tab.folderID == nil, let previous, previous.spaceID == tab.spaceID {
            tab.folderID = previous.folderID
        }

        var index = tabs.endIndex
        if let previous, let previousIndex = tabs.firstIndex(where: { $0.id == previous.id }) {
            // NB: Tabs a tab opens go after it, and after the tabs it opened before them, as in other browsers.
            index = previousIndex + 1
        }
        // NB: Tiles stay at the start, before the list.
        index = tab.isPinned ? min(index, pinnedCount) : max(index, pinnedCount)
        tabs.insert(tab, at: index)
        BrowserController.log("tab inserted at \(index) of \(tabs.count), after \(previous.map { String($0.id) } ?? "none"), pinned \(tab.isPinned), list \(listTabs.map { String($0.id) }.joined(separator: ","))")
        let shows = activate || selectedTabID == nil
        recordInSession(tab, at: index, active: shows)
        if shows {
            select(tab)
        }
        saveSidebar()
    }

    // Puts a tab at a place in the list, as a reopened tab goes back where it was.
    func insert(_ tab: TabModel, at index: Int, activate: Bool) {
        insert(tab, after: tabs.last, activate: activate, joinsFolder: false)
        moveTab(tab, toIndex: index)
    }

    // MARK: Switching tabs

    // The bookmark editor sheet on this window, while it shows (LAD-31).
    var bookmarkEditor: BookmarkEditorRequest?
    // The card that adds or edits a container (LAD-27), and the container Settings asked to remove, once agreed to.
    var containerEditor: ContainerEditorRequest?
    var containerPendingRemoval: String?

    // ⌘D and the address field's star: a new bookmark of the page, or its bookmark to edit.
    func toggleBookmarkEditor() {
        guard let tab = selectedTab, let url = tab.url else { return }
        if let bookmark = LBBookmarks.bookmark(for: url) {
            bookmarkEditor = BookmarkEditorRequest(kind: .editBookmark(bookmark))
        } else {
            bookmarkEditor = BookmarkEditorRequest(kind: .addPage(tab))
        }
    }

    // A window opens with the keyboard in its page, unless it opens to type a new tab's address.
    // NB: AppKit gives a new window's keyboard to the first control that takes it, which is the address field now that
    //     the tab list is no table, and the field then kept the site it first showed, as while the user edits it.
    // NB: A field with the keyboard is AppKit's doing only straight after the window is there. A moment later somebody
    //     may have put it there: the second pass took the keyboard from the address field 0.3 s after every window
    //     opened, so ⌘L, a click or an assistive app's focus in that time was undone, and what was then typed was lost.
    //     The second pass takes it from a field only in the key window and when no key or button went down since the
    //     window opened.
    private func giveKeyboardToPageAtOpen() {
        let opened = Date()
        for delay in [0.0, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let nsWindow = self.nsWindow, !self.isComposingNewTab else { return }
                    if nsWindow.firstResponder is NSText {
                        if delay > 0 {
                            let sinceOpened = Date().timeIntervalSince(opened)
                            let sinceInput = min(
                                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown),
                                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown))
                            guard nsWindow.isKeyWindow, sinceInput > sinceOpened else { return }
                        }
                        // AppKit's choice goes, whether or not there is a page yet to have the keyboard instead.
                        nsWindow.makeFirstResponder(nil)
                    } else {
                        guard nsWindow.firstResponder == nil || nsWindow.firstResponder === nsWindow else { return }
                    }
                    self.focusPage()
                }
            }
        }
    }

    // The page is in use again, after one of Spinne's own pages was shown over it or the window had no tab: it has the
    // keyboard again, so that keys typed don't go nowhere until it is clicked, unless something else has it or is about to.
    // NB: Decided when it acts, a moment later, and from what the window knows as well as from who has the keyboard: a
    //     field that was just given the keyboard, as the address field by ⌘L while a tab opens, is the window's first
    //     responder only a turn after it is said to be focused, and the page took the keyboard from under it.
    func givePageKeyboardIfUnclaimed() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let nsWindow = self.nsWindow else { return }
                guard !self.addressIsFocused, !self.isComposingNewTab, self.commandBarTarget == nil, !self.holdsSidebarOut else { return }
                guard nsWindow.firstResponder == nil || nsWindow.firstResponder === nsWindow else { return }
                guard let tab = self.selectedTab, tab.nativePage == nil else { return }
                self.focusPage()
            }
        }
    }

    // Gives the keyboard to the page shown, as after the find bar closes.
    func focusPage() {
        guard let nsWindow, let contentView = nsWindow.contentView else { return }
        func pageView(in view: NSView) -> LBPageView? {
            if let page = view as? LBPageView, page.tab != nil { return page }
            for subview in view.subviews {
                if let page = pageView(in: subview) { return page }
            }
            return nil
        }
        if let page = pageView(in: contentView) {
            nsWindow.makeFirstResponder(page)
        }
    }

    func select(_ tab: TabModel) {
        guard contains(viewID: tab.id) else { return }
        if tab.id != selectedTabID {
            selectedTab?.closeSelectDropdown(itemID: nil, reason: "tab switch")
        }
        selectedTabID = tab.id
        isComposingNewTab = false
        if !tab.isPinned, let spaceID = tab.spaceID {
            // NB: Showing a tab of another Space (as a page asking to be shown) shows that Space.
            activeSpaceID = spaceID
            lastListTabID = tab.id
            lastShownInSpace[spaceID] = tab.id
            saveSidebar()
        }
        if tab.sessionWindowID != 0 {
            LBSession.activeTabChanged(tab.sessionTab)
        }
    }

    // ⌘1 to ⌘8 show the tab of that number, and ⌘9 the last one, as in other browsers.
    // Over the tiles, then the active Space's list.
    func selectTab(number: Int) {
        let visible = visibleTabs
        guard !visible.isEmpty else { return }
        let index = number >= 9 ? visible.count - 1 : number - 1
        BrowserController.log("⌘\(number) picks \(index) of \(visible.map { String($0.id) }.joined(separator: ",")), rows \(sidebarItems().compactMap { $0.tab.map { String($0.id) } }.joined(separator: ","))")
        guard visible.indices.contains(index) else { return }
        select(visible[index])
    }

    // ⌃Tab and ⌃⇧Tab, around the tiles and the active Space's list.
    func selectNextTab(by offset: Int) {
        let visible = visibleTabs
        guard !visible.isEmpty else { return }
        guard let selectedTabID, let index = visible.firstIndex(where: { $0.id == selectedTabID }) else {
            select(visible[0])
            return
        }
        let count = visible.count
        select(visible[((index + offset) % count + count) % count])
    }

    // Reorders the sidebar's list, by places in the active Space's list.
    // Puts a tab of the active Space's list before a row of the sidebar's list, in the folder of that row.
    func moveTab(_ tab: TabModel, toListIndex destination: Int) {
        let rows = sidebarItems()
        guard let index = rows.firstIndex(where: { $0.tab?.id == tab.id }) else { return }
        moveSidebarItem(from: index, to: min(max(destination, 0), rows.count))
    }

    // The active Space's tabs take the places in the window's list that they had, in the new order.
    func reorderList(_ list: [TabModel]) {
        let places = tabs.indices.filter { !tabs[$0].isPinned && tabs[$0].spaceID == activeSpaceID }
        for (place, tab) in zip(places, list) {
            tabs[place] = tab
        }
        recordTabOrder()
    }

    // The tab the window shows once the tab it showed leaves the active Space's list (closed, moved): the one that
    // took its place, or the one above if it was the last. With none left, nothing.
    private func showNeighbour(after list: [TabModel], removed: TabModel) {
        guard let index = list.firstIndex(where: { $0.id == removed.id }) else { return }
        selectedTabID = nil
        let remaining = listTabs
        if !remaining.isEmpty {
            select(remaining[min(index, remaining.count - 1)])
        }
    }

    // Puts a tab that is in this window at another place, counted over tiles and list. A tile stays among the tiles,
    // and a tab of the list in the list.
    func moveTab(_ tab: TabModel, toIndex destination: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        let count = pinnedCount
        let clamped = tab.isPinned ? min(max(destination, 0), count) : min(max(destination, count), tabs.count)
        tabs.insert(tab, at: clamped)
        recordTabOrder()
    }

    // MARK: Spaces

    // Shows a Space: the tab it showed last, or its first; with none, the address field opens for a new tab.
    func switchToSpace(_ spaceID: String, composingIfEmpty: Bool = true) {
        selectedTab?.closeSelectDropdown(itemID: nil, reason: "space switch")
        guard spaces.contains(where: { $0.id == spaceID }) else { return }
        activeSpaceID = spaceID
        let list = listTabs
        if let tab = list.first(where: { $0.id == lastShownInSpace[spaceID] }) ?? list.first {
            select(tab)
        } else {
            selectedTabID = nil
            if composingIfEmpty {
                composeNewTab()
            }
        }
        saveSidebar()
    }

    // ⌃1 to ⌃9.
    func switchToSpace(number: Int) {
        guard spaces.indices.contains(number - 1) else { return }
        switchToSpace(spaces[number - 1].id)
    }

    // ⌘⌥→ and ⌘⌥←, and a swipe on the sidebar. It stops at the first and the last, as pages swiped do.
    // MARK: Swiping between Spaces (LAD-62)

    // How far the fingers have swiped over the sidebar, in sidebar widths: to the right brings in the Space before,
    // to the left the one after. The shown list moves half as far, as in Zen, and the next one comes in beside it.
    var spaceSwipeAmount: Double = 0
    // The Space that was left, while the list of the Space swiped to settles in its place.
    private(set) var spaceSwipeSettlingFromID: String?

    // How far a swipe must go, or how fast, to move to the next Space; and how far past the last one to add a Space.
    static let spaceSwipeCommitAmount = 0.25
    static let spaceAddSwipeAmount = 0.8

    // The Space a swipe brings in: the one before, wrapping around from the first, or the one after. Past the last
    // there is none, and the swipe adds one.
    func spaceForSwipe(amount: Double) -> Space? {
        guard !isPrivate, amount != 0, let index = spaces.firstIndex(where: { $0.id == activeSpaceID }) else { return nil }
        if amount > 0 {
            guard spaces.count > 1 else { return nil }
            return spaces[(index - 1 + spaces.count) % spaces.count]
        }
        return index + 1 < spaces.count ? spaces[index + 1] : nil
    }

    // The Space beside the shown one during a swipe, or as it settles.
    var spaceSwipeNeighbour: Space? {
        if let spaceSwipeSettlingFromID {
            return spaces.first { $0.id == spaceSwipeSettlingFromID }
        }
        return spaceForSwipe(amount: spaceSwipeAmount)
    }

    // Whether the swipe goes past the last Space, to add one.
    var spaceSwipeAddsSpace: Bool {
        !isPrivate && spaceSwipeSettlingFromID == nil && spaceSwipeAmount < 0 && spaceForSwipe(amount: spaceSwipeAmount) == nil
    }

    // How far a swipe that adds a Space has gone: 1 is far enough. Beyond it the swipe is held back, as by a band.
    var spaceAddSwipeProgress: Double {
        guard spaceSwipeAddsSpace else { return 0 }
        let progress = -spaceSwipeAmount / Self.spaceAddSwipeAmount
        guard progress > 1 else { return progress }
        return 1 + 0.2 * (1 - exp(-(progress - 1) * 0.08 / 0.2))
    }

    func beginSpaceSwipe() {
        spaceSwipeSettlingFromID = nil
        spaceSwipeAmount = 0
    }

    // The fingers let go, at a speed in sidebar widths a second: on to the next Space, or back.
    func endSpaceSwipe(velocity: Double) {
        let amount = spaceSwipeAmount
        let settle = Animation.spring(duration: 0.25, bounce: 0)
        if spaceSwipeAddsSpace {
            let adds = spaceAddSwipeProgress >= 1
            BrowserController.log("Space swipe ends past the last: \(adds ? "adds a Space" : "back")")
            withAnimation(settle) { spaceSwipeAmount = 0 }
            if adds {
                addSpace()
            }
            return
        }
        // NB: A flick counts as much as a tenth of a second's travel at that speed, toward the swipe's own side.
        let flick = amount == 0 ? 0 : max(0, velocity * (amount < 0 ? -1 : 1)) * 0.1
        guard let target = spaceForSwipe(amount: amount), abs(amount) + 0.5 * flick >= Self.spaceSwipeCommitAmount else {
            BrowserController.log("Space swipe ends: back, at \(String(format: "%.2f", amount))")
            withAnimation(settle) { spaceSwipeAmount = 0 }
            return
        }
        BrowserController.log("Space swipe ends: to \(target.name), at \(String(format: "%.2f", amount)), speed \(String(format: "%.2f", velocity))")
        // NB: The Space swiped to is shown at once, with its list where it was beside the other, and the list of the
        //     one left beside it on the other side; both then settle.
        let left = activeSpaceID
        switchToSpace(target.id, composingIfEmpty: false)
        spaceSwipeSettlingFromID = left
        spaceSwipeAmount = amount + (amount < 0 ? 2 : -2)
        withAnimation(settle) {
            spaceSwipeAmount = 0
        } completion: { [weak self] in
            guard let self, self.spaceSwipeAmount == 0 else { return }
            self.spaceSwipeSettlingFromID = nil
        }
    }

    func switchToAdjacentSpace(by offset: Int) {
        guard let index = spaces.firstIndex(where: { $0.id == activeSpaceID }) else { return }
        let next = index + offset
        guard spaces.indices.contains(next) else { return }
        switchToSpace(spaces[next].id)
    }

    // A new Space, "Space N" with the first N free, and a theme of its own. The window shows it, and its editor opens.
    func addSpace() {
        guard !isPrivate else { return }
        var number = spaces.count + 1
        while !isSpaceNameAvailable("Space \(number)", for: nil) {
            number += 1
        }
        let space = Space(name: "Space \(number)", theme: SpaceTheme.next(after: spaces.map(\.theme)))
        spaceBeforeCreating = activeSpaceID
        spaces.append(space)
        // NB: Its setup shows in the sidebar, as in Zen (LAD-63), and takes the keyboard; the address field gets it
        //     once the Space is made.
        switchToSpace(space.id, composingIfEmpty: false)
        creatingSpaceID = space.id
    }

    // A Space made all at once, as the welcome makes those the user added there (LAD-73); the window stays where it is.
    func addSpace(named name: String, icon: String, theme: SpaceTheme, keepsSitesApart: Bool) {
        guard !isPrivate, isSpaceNameAvailable(name, for: nil) else { return }
        let space = Space(name: name, icon: icon, theme: theme)
        spaces.append(space)
        saveSidebar()
        if keepsSitesApart {
            setKeepsSitesApart(true, forSpace: space.id)
        }
    }

    // The Space being set up in the sidebar, which is only kept if the user makes it, and the one shown before it.
    var creatingSpaceID: String? { didSet { holdsSidebarOutDidChange() } }
    private var spaceBeforeCreating: String?

    // The setup's Create: the Space as set up, which the window then shows, with the address field for a first tab.
    func finishCreatingSpace(name: String, icon: String, theme: SpaceTheme, keepsSitesApart: Bool) {
        guard let spaceID = creatingSpaceID else { return }
        updateSpace(spaceID, name: name, icon: icon, theme: theme)
        if keepsSitesApart {
            setKeepsSitesApart(true, forSpace: spaceID)
        }
        creatingSpaceID = nil
        spaceBeforeCreating = nil
        previewTheme = nil
        BrowserController.log("Space created: \(spaces.count) Spaces")
        if tabs(inSpace: spaceID).isEmpty {
            composeNewTab()
        }
    }

    // The setup's Cancel: the Space goes, and the one shown before it shows again.
    func cancelCreatingSpace() {
        guard let spaceID = creatingSpaceID else { return }
        creatingSpaceID = nil
        previewTheme = nil
        let back = spaceBeforeCreating
        spaceBeforeCreating = nil
        if let back, spaces.contains(where: { $0.id == back }) {
            switchToSpace(back, composingIfEmpty: false)
        }
        if tabs(inSpace: spaceID).isEmpty, spaces.count > 1 {
            spaces.removeAll { $0.id == spaceID }
            saveSidebar()
        }
    }

    // The editor closes. An empty Space then has the keyboard in the address field, for its first tab.
    // The theme being edited, which the window shows while the editor is open (LAD-50).
    var previewTheme: SpaceTheme? {
        didSet {
            if editingThemeSpaceID != nil, previewTheme != oldValue { keepPickedThemeSoon() }
        }
    }

    // What the window is coloured with: the private window's purple, or its Space's theme, or the one being edited.
    var shownTheme: SpaceTheme {
        if isPrivate { return .privateWindow }
        if let previewTheme, editingSpaceID == activeSpaceID || creatingSpaceID == activeSpaceID || editingThemeSpaceID == activeSpaceID {
            return previewTheme
        }
        return activeSpace.theme
    }

    // The theme picker beside the sidebar, from the sidebar's Edit Theme (as in Zen): the window shows the theme as it
    // changes, and the Space keeps it when the picker closes.
    private(set) var editingThemeSpaceID: String? { didSet { holdsSidebarOutDidChange() } }

    // Where the picker opens from: the right click whose menu asked for it, in the window's content from its top left,
    // or nil for the sidebar's top row.
    private(set) var themePickerAnchor: CGPoint?

    func startEditingTheme(atRightClick: Bool = false) {
        guard !isPrivate else { return }
        themePickerAnchor = atRightClick ? SecondaryClick.take(in: nsWindow) : nil
        previewTheme = activeSpace.theme
        themeBeforeEditing = activeSpace.theme
        editingThemeSpaceID = activeSpaceID
    }

    // The Space's theme when the picker opened, which Escape goes back to.
    private var themeBeforeEditing: SpaceTheme?
    private var keepThemeWork: DispatchWorkItem?

    // NB: The Space keeps what the picker shows a moment after each change, not only when the picker closes: a quit or
    //     a crash with the picker open lost every change made in it.
    private func keepPickedThemeSoon() {
        keepThemeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.keepPickedTheme() }
        keepThemeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func keepPickedTheme() {
        keepThemeWork?.cancel()
        keepThemeWork = nil
        guard let spaceID = editingThemeSpaceID, let theme = previewTheme,
            let index = spaces.firstIndex(where: { $0.id == spaceID }), spaces[index].theme != theme else { return }
        spaces[index].theme = theme
        saveSidebar()
    }

    func finishEditingTheme(keeping keep: Bool = true) {
        guard let spaceID = editingThemeSpaceID else { return }
        if keep {
            keepPickedTheme()
        } else {
            keepThemeWork?.cancel()
            keepThemeWork = nil
            if let theme = themeBeforeEditing, let index = spaces.firstIndex(where: { $0.id == spaceID }), spaces[index].theme != theme {
                spaces[index].theme = theme
                saveSidebar()
            }
        }
        themeBeforeEditing = nil
        editingThemeSpaceID = nil
        previewTheme = nil
    }

    func finishEditingSpace() {
        previewTheme = nil
        editingSpaceID = nil
        if selectedTabID == nil {
            composeNewTab()
        }
    }

    // Names are unique in a window, case ignored, so that "Move to <name>" names one Space.
    func isSpaceNameAvailable(_ name: String, for spaceID: String?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return !spaces.contains { $0.id != spaceID && $0.name.compare(trimmed, options: .caseInsensitive) == .orderedSame }
    }

    func updateSpace(_ spaceID: String, name: String, icon: String, theme: SpaceTheme) {
        guard let index = spaces.firstIndex(where: { $0.id == spaceID }), isSpaceNameAvailable(name, for: spaceID) else { return }
        let oldName = spaces[index].name
        spaces[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if spaces[index].name != oldName {
            SiteRules.shared.spaceRenamed(from: oldName, to: spaces[index])
        }
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        // NB: A symbol of the icon picker is kept whole, by its name (LAD-63).
        spaces[index].icon = trimmed.hasPrefix(Space.symbolPrefix) ? trimmed : String(trimmed.prefix(1))
        spaces[index].theme = theme
        saveSidebar()
    }

    // The container a new tab of the active Space is in, or nil.
    var containerOfActiveSpace: String? {
        isPrivate ? nil : spaces.first { $0.id == activeSpaceID }?.containerID
    }

    func container(ofSpace spaceID: String?) -> String? {
        guard !isPrivate, let spaceID else { return nil }
        return spaces.first { $0.id == spaceID }?.containerID
    }

    // The Space of this window with a container, made if there is none: one like the container's Space in another
    // window, or else a Personal one.
    private func space(forContainer containerID: String?) -> String {
        if let existing = spaces.first(where: { $0.containerID == containerID }) {
            return existing.id
        }
        let elsewhere = BrowserController.shared.allWindows.lazy.flatMap(\.spaces).first { $0.containerID == containerID && containerID != nil }
        var space = elsewhere.map { Space(name: $0.name, icon: $0.icon, theme: $0.theme) } ?? Space.personal()
        space.containerID = containerID
        let name = space.name
        var number = 2
        while !isSpaceNameAvailable(space.name, for: nil) {
            space.name = "\(name) \(number)"
            number += 1
        }
        spaces.append(space)
        saveSidebar()
        return space.id
    }

    // A tab's pages keep their cookies and storage in its container, which a tab can't leave, so it only moves to a
    // Space with the same one, or to any if its container is one of the user's (LAD-27).
    func canMove(_ tab: TabModel, toSpace spaceID: String) -> Bool {
        canHold(tab, inSpace: spaceID)
    }

    // A Space keeps its sites apart, or stops, only while it has no tabs: the pages of a tab can't change containers.
    func setKeepsSitesApart(_ keepsApart: Bool, forSpace spaceID: String) {
        guard !isPrivate, let index = spaces.firstIndex(where: { $0.id == spaceID }), tabs(inSpace: spaceID).isEmpty else { return }
        guard spaces[index].keepsSitesApart != keepsApart else { return }
        if keepsApart {
            spaces[index].containerID = UUID().uuidString.lowercased()
        } else if let containerID = spaces[index].containerID {
            spaces[index].containerID = nil
            LBTab.deleteContainer(containerID)
        }
        saveSidebar()
    }

    // Delete Space: a Space with tabs asks first. The last Space stays.
    func requestDeleteSpace(_ spaceID: String) {
        guard spaces.count > 1 else { return }
        if tabCountEverywhere(inSpace: spaceID) == 0 {
            deleteSpace(spaceID)
        } else {
            spacePendingDeletion = spaceID
        }
    }

    // Its tabs close, and ⇧⌘T can bring them back (into the active Space, as their own is gone).
    func deleteSpace(_ spaceID: String) {
        spacePendingDeletion = nil
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        if spaceID == activeSpaceID {
            switchToSpace(spaces[index == 0 ? 1 : index - 1].id)
        }
        for tab in tabs(inSpace: spaceID) {
            close(tab)
        }
        let containerID = spaces[index].containerID
        let deleted = spaces.remove(at: index)
        let others = BrowserController.shared.allWindows.filter { $0 !== self && !$0.isPrivate && !$0.isPopup }
        for other in others {
            other.sharedSpaceDeleted(spaceID)
        }
        // Its site rules go too, unless another window has a Space they name still.
        let namedElsewhere = BrowserController.shared.allWindows.contains { other in
            other !== self && other.spaces.contains { $0.containerID == deleted.containerID && $0.name.compare(deleted.name, options: .caseInsensitive) == .orderedSame }
        }
        if !namedElsewhere {
            SiteRules.shared.spaceDeleted(deleted)
        }
        // What the Space's container kept goes with it, once its tabs have closed.
        // NB: Not while another window still has a Space in that container: its sign-ins are in use there.
        if let containerID, !others.contains(where: { $0.spaces.contains { $0.containerID == containerID } }) {
            LBTab.deleteContainer(containerID)
        }
        deleteFolders(inSpace: spaceID)
        lastShownInSpace.removeValue(forKey: spaceID)
        saveSidebar()
    }

    // Moves a tab of the list to another Space of the window. The window stays on its Space; if it showed the tab, it
    // shows the next one.
    // A tab to reopen in another Space's container, once the user agrees to (LAD-54).
    struct ContainerMoveRequest: Equatable {
        let tabID: UInt64
        let spaceID: String
    }
    var containerMoveRequest: ContainerMoveRequest?

    // Moves a tab to another Space as the user asked: as it is, if the Space is of the tab's container, or else, once
    // the user agrees, reopened at its address in that Space's container, as its pages can't leave their own.
    func requestMove(_ tab: TabModel, toSpace spaceID: String) {
        guard !tab.isPinned, tab.spaceID != spaceID, spaces.contains(where: { $0.id == spaceID }) else { return }
        if canMove(tab, toSpace: spaceID) {
            move(tab, toSpace: spaceID)
        } else if tab.url != nil {
            containerMoveRequest = ContainerMoveRequest(tabID: tab.id, spaceID: spaceID)
        }
    }

    // Whether a tab can go to the Space at all: moved, or reopened there.
    func canRequestMove(_ tab: TabModel, toSpace spaceID: String) -> Bool {
        !tab.isPinned && tab.spaceID != spaceID && (canMove(tab, toSpace: spaceID) || tab.url != nil)
    }

    // The tab closes, and a tab at its address opens at the end of the Space's list, in the Space's container. Its
    // history, form data and sign-ins stay behind. Reopen Closed Tab brings the old one back in its own Space.
    func reopen(_ tab: TabModel, inSpace spaceID: String) {
        containerMoveRequest = nil
        guard !tab.isPinned, let url = tab.url, spaces.contains(where: { $0.id == spaceID }),
            let copy = TabModel(isPrivate: isPrivate, container: container(ofSpace: spaceID)) else { return }
        copy.matchViewport(of: tab)
        copy.load(url)
        copy.spaceID = spaceID
        insert(copy, after: tabs.last, activate: false, joinsFolder: false)
        close(tab)
        saveSidebar()
    }

    func move(_ tab: TabModel, toSpace spaceID: String) {
        guard !tab.isPinned, tab.spaceID != spaceID, spaces.contains(where: { $0.id == spaceID }) else { return }
        guard canMove(tab, toSpace: spaceID) else { return }
        let wasShown = tab.id == selectedTabID
        let list = listTabs
        tab.spaceID = spaceID
        tab.folderID = nil
        if wasShown {
            selectedTabID = nil
            showNeighbour(after: list, removed: tab)
            if selectedTabID == nil {
                composeNewTab()
            }
        }
        saveSidebar()
    }

    // MARK: The same Spaces in every window

    // A new window starts with the Spaces of the window it was opened from, as they are there: the same IDs, names,
    // icons, themes and containers. Its tabs are its own.
    func startWithSpaces(of source: WindowModel) {
        guard !isPrivate, !isPopup, tabs.isEmpty, !source.isPrivate, !source.isPopup else { return }
        let shared = source.spaces.filter { $0.id != source.creatingSpaceID }
        openedFrom = source
        guard !shared.isEmpty else { return }
        spaces = shared
        activeSpaceID = shared.contains { $0.id == source.activeSpaceID } ? source.activeSpaceID : shared[0].id
    }

    private var isTakingSharedSpaces = false

    // What changed in this window's Spaces goes to the other windows: a Space's name, icon and theme, and a new Space.
    // A Space being set up is not one yet.
    private func shareSpaces() {
        guard !isPrivate, !isPopup, !isTakingSharedSpaces else { return }
        let shared = spaces.filter { $0.id != creatingSpaceID }
        for other in BrowserController.shared.allWindows where other !== self && !other.isPrivate && !other.isPopup {
            other.takeShared(shared)
        }
    }

    private func takeShared(_ shared: [Space]) {
        var changed = false
        for space in shared {
            if let index = spaces.firstIndex(where: { $0.id == space.id }) {
                if spaces[index].name != space.name || spaces[index].icon != space.icon || spaces[index].theme != space.theme {
                    spaces[index].name = space.name
                    spaces[index].icon = space.icon
                    spaces[index].theme = space.theme
                    changed = true
                }
                // NB: Tabs open here stay in the container they were opened in.
                if spaces[index].containerID != space.containerID, tabs(inSpace: space.id).isEmpty {
                    spaces[index].containerID = space.containerID
                    changed = true
                }
            } else if !spaces.contains(where: { $0.name.compare(space.name, options: .caseInsensitive) == .orderedSame }) {
                spaces.append(space)
                changed = true
            }
        }
        if changed {
            isTakingSharedSpaces = true
            saveSidebar()
            isTakingSharedSpaces = false
        }
    }

    // A Space deleted in another window goes from this one too, with its tabs here, which the user was asked about.
    private func sharedSpaceDeleted(_ spaceID: String) {
        guard spaces.count > 1, let index = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        // NB: Nothing is shared from here meanwhile, or the tabs' closing would hand the Space back to the window
        //     that deleted it.
        isTakingSharedSpaces = true
        defer { isTakingSharedSpaces = false }
        if editingSpaceID == spaceID {
            editingSpaceID = nil
        }
        if spaceID == activeSpaceID {
            switchToSpace(spaces[index == 0 ? 1 : index - 1].id)
        }
        for tab in tabs(inSpace: spaceID) {
            close(tab)
        }
        spaces.removeAll { $0.id == spaceID }
        deleteFolders(inSpace: spaceID)
        lastShownInSpace.removeValue(forKey: spaceID)
        saveSidebar()
    }

    // The Space's tabs in every window that has it, which go with it.
    func tabCountEverywhere(inSpace spaceID: String) -> Int {
        guard !isPrivate else { return tabs(inSpace: spaceID).count }
        return BrowserController.shared.allWindows.filter { !$0.isPrivate && !$0.isPopup || $0 === self }
            .reduce(0) { $0 + $1.tabs(inSpace: spaceID).count }
    }

    // A launch with no window to restore: the first window has the Spaces of the window used last, in place of the one
    // every window opens with. Only while it has no tab, which would be in a Space that goes.
    func startWithSpacesOfLastRun() {
        guard !isPrivate, tabs.isEmpty, let record = SidebarStore.shared.lastSpaces, !record.spaces.isEmpty else { return }
        startWithSpaces(kept: record)
        BrowserController.log("first window: starts with the \(spaces.count) Spaces of the last run")
        saveSidebar()
    }

    func startWithSpaces(kept record: SidebarStore.WindowRecord?) {
        guard !isPrivate, !isPopup, tabs.isEmpty, let record, !record.spaces.isEmpty else { return }
        spaces = record.spaces.map { Space(record: $0) }
        activeSpaceID = spaces.contains { $0.id == record.activeSpace } ? record.activeSpace : spaces[0].id
    }

    // Takes the Spaces a stored window had: a Space this window has by name already takes its tabs. Returns each stored
    // Space's ID in this window. The stored window's active Space becomes the active one.
    private func adoptSpaces(of record: SidebarStore.WindowRecord?) -> [String: String] {
        guard let record, !isPrivate else { return [:] }
        var ids: [String: String] = [:]
        for stored in record.spaces {
            // NB: Only a Space with the same container takes a stored one's tabs, which must stay in theirs.
            if let existing = spaces.first(where: { $0.name.compare(stored.name, options: .caseInsensitive) == .orderedSame && $0.containerID == stored.container }) {
                ids[stored.id] = existing.id
                // NB: A window that opens has a Personal Space of its own already, with the first theme: the stored one's
                //     look wins while it holds no tabs, so the user's theme and icon come back.
                if tabs(inSpace: existing.id).isEmpty, let index = spaces.firstIndex(where: { $0.id == existing.id }) {
                    let restored = Space(record: stored)
                    spaces[index].theme = restored.theme
                    spaces[index].icon = restored.icon
                }
            } else {
                var space = Space(record: stored)
                if spaces.contains(where: { $0.id == space.id }) {
                    space.id = UUID().uuidString
                }
                // Names are unique in a window, so one that a Space of another container has takes a number.
                var number = 2
                let name = space.name
                while !isSpaceNameAvailable(space.name, for: nil) {
                    space.name = "\(name) \(number)"
                    number += 1
                }
                spaces.append(space)
                ids[stored.id] = space.id
            }
        }
        if let active = ids[record.activeSpace] {
            activeSpaceID = active
        }
        return ids
    }

    // Takes the folders a stored window had, in the Spaces it took, with new IDs if this window has theirs already.
    // Returns each stored folder's ID in this window.
    private func adoptFolders(of record: SidebarStore.WindowRecord?, spaceIDs: [String: String]) -> [String: String] {
        guard let record, !isPrivate else { return [:] }
        var ids: [String: String] = [:]
        for stored in record.folders {
            guard spaceIDs[stored.space] != nil else { continue }
            ids[stored.id] = folders.contains { $0.id == stored.id } ? UUID().uuidString : stored.id
        }
        for stored in record.folders {
            guard let id = ids[stored.id], let spaceID = spaceIDs[stored.space] else { continue }
            folders.append(TabFolder(id: id, name: stored.name, spaceID: spaceID, parentID: stored.parent.flatMap { ids[$0] }, isCollapsed: stored.collapsed))
        }
        return ids
    }

    // What Sidebar.json keeps of this window: its Spaces and folders, and the Space and folder of each tab.
    func saveSidebar() {
        // NB: Called after every change to the list, so a split never keeps a tab that left it.
        pruneSplits()
        guard !isPrivate else { return }
        shareSpaces()
        // NB: The Spaces are kept for the next launch even while the window has no tab, and so no ID to be kept by: a
        //     Space renamed and themed in a window with no tab was gone after a quit.
        var lastSpaces = SidebarStore.WindowRecord()
        lastSpaces.spaces = spaces.map(\.record)
        lastSpaces.activeSpace = activeSpaceID
        SidebarStore.shared.setLastSpaces(lastSpaces)
        guard sessionWindowID != 0 else { return }
        var record = SidebarStore.WindowRecord()
        record.spaces = spaces.map(\.record)
        record.activeSpace = activeSpaceID
        for tab in tabs where !tab.isPinned && tab.sessionWindowID == sessionWindowID {
            let tabID = LBSession.sessionTabID(of: tab.sessionTab)
            guard tabID != 0, let spaceID = tab.spaceID else { continue }
            record.tabSpaces[String(tabID)] = spaceID
            if let folderID = tab.folderID {
                record.tabFolders[String(tabID)] = folderID
            }
        }
        // The container of each tab in one of the user's (LAD-27), tiles too: a tab comes back in it.
        for tab in tabs where tab.sessionWindowID == sessionWindowID {
            let tabID = LBSession.sessionTabID(of: tab.sessionTab)
            guard tabID != 0, let containerID = tab.containerID, ContainerStore.shared.has(containerID) else { continue }
            record.tabContainers[String(tabID)] = containerID
        }
        record.folders = folders.map(\.record)
        for (spaceID, viewID) in lastShownInSpace {
            guard let tab = tabs.first(where: { $0.id == viewID }), tab.sessionWindowID == sessionWindowID else { continue }
            let tabID = LBSession.sessionTabID(of: tab.sessionTab)
            if tabID != 0 {
                record.lastShown[spaceID] = tabID
            }
        }
        SidebarStore.shared.setWindow(record, for: sessionWindowID)
    }

    private func recordClosed(_ tab: TabModel, position: Int? = nil, keepForReopening: Bool) {
        guard tab.sessionWindowID != 0 else { return }
        SidebarStore.shared.tabClosed(LBSession.sessionTabID(of: tab.sessionTab), space: tab.spaceID, position: position,
            container: ContainerStore.shared.has(tab.containerID) ? tab.containerID : nil, keepForReopening: keepForReopening)
        LBSession.tabClosed(tab.sessionTab, keepForReopening: keepForReopening)
        tab.sessionWindowID = 0
    }

    // MARK: Pinned tiles

    // The tab becomes a tile, after the others, pinned at the address it is on.
    func pin(_ tab: TabModel) {
        guard !tab.isPinned, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        tab.pinnedURL = tab.url ?? LBHub.newTabPageURL
        tab.spaceID = nil
        tab.folderID = nil
        tabs.insert(tab, at: pinnedCount)
        recordPinned(tab)
        saveSidebar()
    }

    // The tile becomes a tab again, at the top of the list.
    func unpin(_ tab: TabModel) {
        guard tab.isPinned, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        tab.pinnedURL = nil
        tab.spaceID = activeSpaceID
        tabs.insert(tab, at: pinnedCount)
        if tab.id == selectedTabID {
            lastListTabID = tab.id
            lastShownInSpace[activeSpaceID] = tab.id
        }
        recordPinned(tab)
        saveSidebar()
    }

    // The tile's page goes back to the address it was pinned at, in the same tab, after what it shows now.
    func returnToPinnedSite(_ tab: TabModel) {
        guard let pinnedURL = tab.pinnedURL else { return }
        tab.load(pinnedURL)
    }

    private func recordPinned(_ tab: TabModel) {
        guard tab.sessionWindowID != 0 else { return }
        LBSession.tabPinnedChanged(tab.sessionTab, pinned: tab.isPinned)
        SidebarStore.shared.setPinnedURL(tab.pinnedURL, forSessionTab: LBSession.sessionTabID(of: tab.sessionTab))
        recordTabOrder()
    }

    // A tile isn't closed: it goes back to its address, and the window shows the tab of the list it showed before.
    private func putAway(_ tile: TabModel) {
        if let pinnedURL = tile.pinnedURL, tile.url != pinnedURL {
            tile.load(pinnedURL)
        }
        guard tile.id == selectedTabID else { return }
        let list = listTabs
        if let next = list.first(where: { $0.id == lastListTabID }) ?? list.first {
            select(next)
        }
    }

    // Takes a tab out of this window, to go in another, without closing its page. A window left without tabs closes.
    func detach(_ tab: TabModel) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasSelected = tab.id == selectedTabID
        let list = listTabs
        tabs.remove(at: index)
        beforeUnloadPrompts.removeAll { prompt in
            guard prompt.tabID == tab.id else { return false }
            prompt.answer(true)
            return true
        }
        if wasSelected {
            selectedTabID = nil
            showNeighbour(after: list, removed: tab)
        }
        saveSidebar()
        if tabs.isEmpty {
            nsWindow?.close()
        }
    }

    // MARK: Closing tabs

    // Closes the tab. Closing the current tab shows the one below it, or the one above if it was the last.
    func close(_ tab: TabModel, keepForReopening: Bool = true) {
        if tab.isPinned && contains(viewID: tab.id) {
            putAway(tab)
            return
        }
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasSelected = tab.id == selectedTabID
        let list = listTabs
        let position = tabsOfSpaceSection(of: tab).firstIndex { $0.id == tab.id }
        tabs.remove(at: index)
        // NB: ⇧⌘T opens it again, with its history, in its Space, where it was among the Space's tabs.
        recordClosed(tab, position: position, keepForReopening: keepForReopening)
        tab.close()
        if wasSelected {
            selectedTabID = nil
            showNeighbour(after: list, removed: tab)
        }
        saveSidebar()
        // A popup's window goes with its page.
        if isPopup && tabs.isEmpty {
            nsWindow?.close()
        }
    }

    // The user closes the tab (its close button, or ⌘W). A page that listens for beforeunload may ask them first.
    func closeAskingPage(_ tab: TabModel) {
        guard !tab.isPinned, tab.needsBeforeUnloadCheck else {
            close(tab)
            return
        }
        tab.requestClosePreflight { [weak self, weak tab] mayClose in
            guard mayClose, let self, let tab else { return }
            self.close(tab)
        }
    }

    // The answer to the page's question shown, true to leave the page.
    func answerBeforeUnloadPrompt(leave: Bool) {
        guard !beforeUnloadPrompts.isEmpty else { return }
        let prompt = beforeUnloadPrompts.removeFirst()
        if !leave {
            tabs.first { $0.id == prompt.tabID }?.pageWasNotLeft()
        }
        prompt.answer(leave)
    }

    // MARK: Pickers

    // An <input type=file> asks for files. The open panel is a sheet of the window, which doesn't bring the app forward.
    // NB: For tests, which can't reach a sheet while the app is in the background, launching with
    //     -LadybirdFilePickerAnswer picks without a panel: "cancel", or the paths to pick, separated by colons.
    private func showFilePicker(for tab: TabModel, allowsMultipleFiles: Bool, typeIdentifiers: [String]) {
        if let answer = UserDefaults.standard.string(forKey: "LadybirdFilePickerAnswer") {
            let paths = answer == "cancel" ? [] : answer.split(separator: ":").map(String.init)
            tab.closeFilePicker(paths: allowsMultipleFiles ? paths : Array(paths.prefix(1)))
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = allowsMultipleFiles
        panel.allowedContentTypes = typeIdentifiers.compactMap { UTType($0) }
        panel.message = allowsMultipleFiles ? "Choose files to upload" : "Choose a file to upload"
        let finish: (NSApplication.ModalResponse) -> Void = { [weak tab] response in
            MainActor.assumeIsolated {
                tab?.closeFilePicker(paths: response == .OK ? panel.urls.map(\.path) : [])
            }
        }
        if let nsWindow {
            panel.beginSheetModal(for: nsWindow, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    // An <input type=color> asks for a color. The system's color panel tells the page each color the user tries, and the
    // one it shows when it closes.
    // NB: For tests, launching with -LadybirdColorPickerAnswer picks without the panel: "cancel", or a color as #rrggbb.
    private func showColorPicker(for tab: TabModel, color: NSColor) {
        if let answer = UserDefaults.standard.string(forKey: "LadybirdColorPickerAnswer") {
            if let picked = Self.color(hex: answer) {
                tab.updateColorPicker(picked, closed: false)
                tab.updateColorPicker(picked, closed: true)
            } else {
                tab.updateColorPicker(nil, closed: true)
            }
            return
        }
        ColorPanelSession.shared.begin(for: tab, color: color)
    }

    private static func color(hex: String) -> NSColor? {
        guard hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255, blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }

    // MARK: Closing the window

    // Asks the pages that listen for beforeunload, one after the other, whether the window may close, as the Qt
    // frontend's WindowCloseCoordinator does: the current tab first, then the others, each shown while it is asked.
    // Calls back once: true if all agreed. The window then shows the tab it showed before.
    func runClosePreflight(_ completion: @escaping (Bool) -> Void) {
        guard !isCheckingClose else {
            completion(false)
            return
        }
        let original = selectedTab
        let ordered = (original.map { [$0] } ?? []) + tabs.filter { $0.id != selectedTabID }
        let checking = ordered.filter { $0.needsBeforeUnloadCheck }
        guard !checking.isEmpty else {
            completion(true)
            return
        }
        isCheckingClose = true
        checkNextTab(checking[...], original: original, completion: completion)
    }

    private func checkNextTab(_ remaining: ArraySlice<TabModel>, original: TabModel?, completion: @escaping (Bool) -> Void) {
        guard let tab = remaining.first else {
            isCheckingClose = false
            if let original {
                select(original)
            }
            completion(true)
            return
        }
        guard contains(viewID: tab.id) else {
            checkNextTab(remaining.dropFirst(), original: original, completion: completion)
            return
        }
        select(tab)
        tab.requestClosePreflight { [weak self] mayClose in
            guard let self else { return }
            guard mayClose else {
                self.isCheckingClose = false
                completion(false)
                return
            }
            self.checkNextTab(remaining.dropFirst(), original: original, completion: completion)
        }
    }

    // The close button, or Close Window: closes the window once its pages agree.
    func requestWindowClose() {
        runClosePreflight { [weak self] approved in
            guard approved, let self else { return }
            self.nsWindow?.close()
        }
    }

    // MARK: Placing a popup's window

    // A page asks for the size of its page, not of the window: the window is larger by what is around the page (the
    // strip of a popup's window, or the sidebar and the margins around the page card). It stays on the screen it goes to.
    private func applyPendingPlacement() {
        guard nsWindow != nil, let placement = pendingPlacement else { return }
        pendingPlacement = nil
        // NB: SwiftUI sizes the window for its content after this turn, so the window is placed once it has.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.place(placement) }
        }
    }

    private func place(_ placement: LBWindowPlacement) {
        BrowserController.log("popup placed: has a window \(nsWindow != nil), popup \(isPopup)")
        guard let nsWindow else { return }
        var frame = nsWindow.frame
        let content = nsWindow.contentRect(forFrameRect: frame)
        let pageCardInsets = isPopup ? NSSize(width: 0, height: Self.popupStripHeight) : NSSize(width: 248, height: 16)
        if let width = placement.width?.doubleValue {
            frame.size.width = width + pageCardInsets.width + (frame.width - content.width)
        }
        if let height = placement.height?.doubleValue {
            let newHeight = height + pageCardInsets.height + (frame.height - content.height)
            frame.origin.y += frame.height - newHeight
            frame.size.height = newHeight
        }
        // NB: A page's coordinates start at the top-left of the main screen, AppKit's at its bottom-left.
        let mainScreenTop = NSScreen.screens.first?.frame.maxY ?? 0
        if let x = placement.x?.doubleValue {
            frame.origin.x = x
        }
        if let y = placement.y?.doubleValue {
            frame.origin.y = mainScreenTop - y - frame.height
        }
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.minX, y: frame.maxY)) } ?? nsWindow.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            frame.size.width = min(frame.width, visible.width)
            frame.size.height = min(frame.height, visible.height)
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        nsWindow.setFrame(frame, display: true)
    }

    // MARK: Session

    // A window opened for a tab already in the store under a new window's ID (Move to New Window).
    func adoptSessionWindowID(_ windowID: Int64) {
        guard sessionWindowID == 0, !isPrivate else { return }
        sessionWindowID = windowID
        recordGeometry()
    }

    // The window's ID in the session store, recorded when it is first asked for. 0 for a private window.
    func recordedSessionWindowID() -> Int64 {
        guard !isPrivate else { return 0 }
        if sessionWindowID == 0 {
            sessionWindowID = LBSession.windowOpened()
            recordGeometry()
        }
        return sessionWindowID
    }

    // The window comes back as the session store kept it: its ID, frame and tabs, with their history. The tab it showed
    // shows again.
    func restore(_ saved: LBSessionWindow) {
        keepsOwnFrame = true
        sessionWindowID = saved.sessionWindowID
        pendingSessionGeometry = saved.geometry
        applyPendingSessionGeometry()
        let record = SidebarStore.shared.window(saved.sessionWindowID) ?? SidebarStore.shared.takeClosedWindow(saved.sessionWindowID)
        // NB: The window has only the Space it opened with so far, which the stored Spaces replace. Matched to it by
        //     name alone, a Space the user had renamed came back beside a second, empty Personal, for good.
        if !isPrivate, tabs.isEmpty, let record, !record.spaces.isEmpty {
            spaces = record.spaces.map { Space(record: $0) }
            activeSpaceID = spaces.contains { $0.id == record.activeSpace } ? record.activeSpace : spaces[0].id
        }
        let spaceIDs = adoptSpaces(of: record)
        let folderIDs = adoptFolders(of: record, spaceIDs: spaceIDs)
        var shown: TabModel?
        var lastShown: [String: UInt64] = [:]
        for (index, savedTab) in saved.tabs.enumerated() {
            let key = String(savedTab.sessionTabID)
            // NB: A tab comes back in the container it was in, which it must be opened in: the user's it was opened
            //     in (LAD-27), or else its Space's.
            let spaceID = savedTab.pinned ? nil : record?.tabSpaces[key].flatMap { spaceIDs[$0] }
            guard let tab = TabModel(container: container(restoring: record?.tabContainers[key], inSpace: spaceID)) else { continue }
            LBSession.restore(tab.sessionTab, from: savedTab)
            tab.sessionWindowID = sessionWindowID
            if savedTab.pinned {
                tab.pinnedURL = SidebarStore.shared.pinnedURL(forSessionTab: savedTab.sessionTabID) ?? savedTab.url
            } else {
                tab.spaceID = spaceID
                tab.folderID = record?.tabFolders[key].flatMap { folderIDs[$0] }
            }
            insert(tab, after: tabs.last, activate: false, joinsFolder: false)
            for (space, tabID) in record?.lastShown ?? [:] where tabID == savedTab.sessionTabID {
                if let spaceID = spaceIDs[space] {
                    lastShown[spaceID] = tab.id
                }
            }
            if index == saved.activeTabIndex {
                shown = tab
            }
        }
        lastShownInSpace.merge(lastShown) { $1 }
        if let shown {
            select(shown)
        }
        saveSidebar()
    }

    // Opens the tabs of a closed tab or window from the session store, from a place in the list.
    func reopen(_ unit: LBReopenedUnit, at startIndex: Int) {
        let windowID = recordedSessionWindowID()
        if unit.wasWindow, let geometry = unit.geometry {
            keepsOwnFrame = true
            pendingSessionGeometry = geometry
            applyPendingSessionGeometry()
        }
        // A closed window brings back its Spaces; a closed tab goes back in its Space, if the window still has it.
        let record = unit.wasWindow ? SidebarStore.shared.takeClosedWindow(unit.unitID) : nil
        let spaceIDs = adoptSpaces(of: record)
        var index = min(max(startIndex, 0), tabs.count)
        var shown: TabModel?
        var placeAt: Int?
        for unitIndex in 0..<unit.tabCount {
            let originalID = unit.tabID(at: unitIndex)
            // NB: The tab comes back in its Space's container, so its Space is found first. One whose Space is gone
            //     goes in the active Space, and so in its container.
            var spaceID: String?
            var ownContainer: String?
            if let record {
                spaceID = record.tabSpaces[String(originalID)].flatMap { spaceIDs[$0] }
                ownContainer = record.tabContainers[String(originalID)]
            } else {
                let closed = SidebarStore.shared.takeClosedTab(originalID)
                spaceID = closed?.space
                placeAt = closed?.position
                ownContainer = closed?.container
            }
            // NB: One of the user's containers it was opened in (LAD-27) comes first, if they still have it.
            let container = container(restoring: ownContainer, inSpace: spaces.contains(where: { $0.id == spaceID }) ? spaceID : activeSpaceID)
            guard let bridgeTab = LBSession.openTab(unitIndex, of: unit, inWindow: windowID, at: index, container: container) else { continue }
            let tab = TabModel(tab: bridgeTab)
            tab.sessionWindowID = windowID
            tab.spaceID = spaceID
            insert(tab, at: index, activate: false)
            if let placeAt {
                place(tab, atPosition: placeAt)
            }
            if unitIndex == unit.activeTabIndex || shown == nil {
                shown = tab
            }
            index += 1
        }
        if let shown {
            select(shown)
        }
    }

    // The tabs among which a tab is listed: its Space's, pinned or not as it is.
    private func tabsOfSpaceSection(of tab: TabModel) -> [TabModel] {
        tabs.filter { $0.isPinned == tab.isPinned && (tab.isPinned || $0.spaceID == tab.spaceID) }
    }

    // A reopened tab goes back where it was among its Space's tabs, or after the last of them if they are fewer now.
    private func place(_ tab: TabModel, atPosition position: Int) {
        let others = tabsOfSpaceSection(of: tab).filter { $0.id != tab.id }
        let without = tabs.filter { $0.id != tab.id }
        let destination: Int
        if position < others.count, let before = without.firstIndex(where: { $0.id == others[max(position, 0)].id }) {
            destination = before
        } else if let last = others.last, let after = without.firstIndex(where: { $0.id == last.id }) {
            destination = after + 1
        } else {
            return
        }
        moveTab(tab, toIndex: destination)
    }

    private func recordInSession(_ tab: TabModel, at index: Int, active: Bool) {
        let windowID = recordedSessionWindowID()
        guard windowID != 0 else { return }
        if tab.sessionWindowID == 0 {
            LBSession.tabOpened(tab.sessionTab, inWindow: windowID, at: index, active: active)
        } else if tab.sessionWindowID != windowID {
            LBSession.tabMoved(tab.sessionTab, toWindow: windowID, at: index)
        }
        tab.sessionWindowID = windowID
    }

    private func recordTabOrder() {
        guard sessionWindowID != 0 else { return }
        LBSession.tabOrderChanged(sessionWindowID, tabs: tabs.filter { $0.sessionWindowID == sessionWindowID }.map(\.sessionTab))
    }

    // The window moved or changed size.
    func recordGeometry() {
        guard sessionWindowID != 0, pendingSessionGeometry == nil, let nsWindow, nsWindow.isVisible else { return }
        let geometry = LBSessionGeometry()
        geometry.frame = nsWindow.frame
        geometry.maximized = nsWindow.isZoomed
        LBSession.windowGeometryChanged(sessionWindowID, geometry: geometry)
    }

    // A restored window comes back where it was, inside a screen that is still there.
    private func applyPendingSessionGeometry() {
        guard nsWindow != nil, pendingSessionGeometry != nil else { return }
        // NB: As a popup's placement, once SwiftUI has sized the window for its content.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let nsWindow = self.nsWindow, let geometry = self.pendingSessionGeometry else { return }
                self.pendingSessionGeometry = nil
                var frame = geometry.frame
                let screen = NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main
                if let visible = screen?.visibleFrame {
                    frame.size.width = min(max(frame.width, nsWindow.minSize.width), visible.width)
                    frame.size.height = min(max(frame.height, nsWindow.minSize.height), visible.height)
                    frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
                    frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
                }
                nsWindow.setFrame(frame, display: true)
                if geometry.maximized && !nsWindow.isZoomed {
                    nsWindow.zoom(nil)
                }
                self.recordGeometry()
            }
        }
    }

    // MARK: Clearing

    // Closes every tab, pinned or not, as when the app quits.
    func closeAllTabs() {
        let closing = tabs
        tabs.removeAll()
        selectedTabID = nil
        for tab in closing {
            tab.close()
        }
    }

    // The Clear button: closes every tab that isn't pinned. ⇧⌘T opens them again, one at a time.
    // FIXME: Keep pinned tabs, once there are any (LAD-48).
    // Tabs in folders stay, as the user put them there to keep them.
    func closeUnpinnedTabs() {
        let closing = listTabs.filter { $0.folderID == nil }
        for tab in closing {
            recordClosed(tab, keepForReopening: true)
        }
        let closingIDs = Set(closing.map(\.id))
        tabs.removeAll { closingIDs.contains($0.id) }
        saveSidebar()
        if !contains(viewID: selectedTabID ?? 0) {
            selectedTabID = nil
            if let tile = tabs.first {
                select(tile)
            }
        }
        for tab in closing {
            tab.close()
        }
    }

    // The window closed: its pages stop running. The session store keeps the window with its tabs, so ⇧⌘T opens it
    // again (or the next launch, as the app quits or for the last window).
    func windowDidClose() {
        let prompts = beforeUnloadPrompts
        beforeUnloadPrompts.removeAll()
        for prompt in prompts {
            prompt.answer(true)
        }
        if sessionWindowID != 0 {
            LBSession.windowClosing(sessionWindowID, activeTabIndex: tabs.firstIndex { $0.id == selectedTabID } ?? 0)
            // NB: As the app quits, the window stays open for the next launch, Spaces and all.
            if !BrowserController.shared.isQuitting {
                SidebarStore.shared.windowClosed(sessionWindowID)
            }
            sessionWindowID = 0
        }
        closeAllTabs()
        BrowserController.shared.unregister(self)
        // The private session ends with the last private window, so the next one starts without its cookies and
        // storage.
        if isPrivate && !BrowserController.shared.hasPrivateWindows {
            LBHub.resetPrivateBrowsingSession()
        }
    }
}

// Where the sidebar is, for every window, kept across launches. Compact mode (LAD-49), as in Arc and Zen: the sidebar
// hides and the page fills the window, and the sidebar slides back over the page while the pointer is at the window's
// edge.
@MainActor
@Observable
final class SidebarLayout {
    static let shared = SidebarLayout()

    private static let compactKey = "LadybirdCompactMode"
    private static let rightKey = "LadybirdSidebarOnRight"
    private static let edgeToEdgeKey = "LadybirdPageEdgeToEdge"

    var isCompact = UserDefaults.standard.bool(forKey: SidebarLayout.compactKey) {
        didSet {
            UserDefaults.standard.set(isCompact, forKey: Self.compactKey)
            layoutDidChange()
        }
    }
    // Tabs on the right (LAD-52): the sidebar on the window's right, the page on its left.
    var isOnRight = UserDefaults.standard.bool(forKey: SidebarLayout.rightKey) {
        didSet {
            UserDefaults.standard.set(isOnRight, forKey: Self.rightKey)
            layoutDidChange()
        }
    }

    // How wide the sidebar is, which the user sets by dragging its edge, as in Zen and Ardia.
    static let widthRange: ClosedRange<CGFloat> = 200...420
    private static let widthKey = "SpinneSidebarWidth"
    var width: CGFloat = {
        let stored = UserDefaults.standard.double(forKey: SidebarLayout.widthKey)
        return stored > 0 ? min(max(stored, SidebarLayout.widthRange.lowerBound), SidebarLayout.widthRange.upperBound) : 256
    }()
    // Kept once the drag ends, not at each step of it.
    func keepWidth() { UserDefaults.standard.set(Double(width), forKey: Self.widthKey) }

    // The page fills the window beside the sidebar, without the margin and rounded corners of a card (LAD-59).
    var isPageEdgeToEdge = UserDefaults.standard.bool(forKey: SidebarLayout.edgeToEdgeKey) {
        didSet {
            UserDefaults.standard.set(isPageEdgeToEdge, forKey: Self.edgeToEdgeKey)
        }
    }

    private func layoutDidChange() {
        for window in BrowserController.shared.allWindows {
            window.compactModeDidChange()
        }
    }

    // Whether a menu is open, such as a tab's context menu, which keeps a peeking sidebar out.
    @ObservationIgnored private(set) var menuIsOpen = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init() {
        observers = [
            NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SidebarLayout.shared.menuIsOpen = true }
            },
            NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { SidebarLayout.shared.menuIsOpen = false }
            },
        ]
    }

    func toggle() { isCompact.toggle() }
}

// Opens the tabs and windows the engine asks for: a link opened in a new tab goes in the window of the tab it was opened
// from, and anything else in the window the user used last. Also moves tabs between windows.
@MainActor
final class BrowserController: NSObject, LBTabOpener {
    static let shared = BrowserController()

    // The windows, the one the user used last at the end.
    private var windows: [WeakWindowModel] = []
    // What the next windows to open start with, in the order they were asked for.
    private struct PendingWindow {
        var tabs: [TabModel]
        var isPrivate = false
        var placement: LBWindowPlacement?
        // Tabs the engine opened while no window was open, which all go in one window.
        var collectsTabsWithoutWindow = false
        // What else the window starts with, as a restored window's tabs.
        var setUp: ((WindowModel) -> Void)?
    }
    private var pendingWindows: [PendingWindow] = []

    // For the tester's checks: -LadybirdLogWindows YES says on stderr how windows and tabs move, and where links from
    // other apps go. No addresses.
    static func log(_ message: @autoclosure () -> String) {
        if UserDefaults.standard.bool(forKey: "LadybirdLogWindows") {
            FileHandle.standardError.write(Data("Windows: \(message())\n".utf8))
        }
    }
    // The app is quitting: windows that close stay open in the stores for the next launch.
    var isQuitting = false
    // Opens a window, from SwiftUI's environment, once a window has given it.
    var openWindow: (() -> Void)?

    private struct WeakWindowModel {
        weak var model: WindowModel?
    }

    private var windowCloseObserver: NSObjectProtocol?
    private var escapeMonitor: Any?
    private var screenshotPressMonitor: Any?
    private var secondaryClickMonitor: Any?
    private var screenshotDrag: (tab: TabModel, pageView: NSView, start: NSPoint)?

    // The strip at the top of the page where the screenshot's buttons are, which a drag doesn't start in.
    private static let screenshotButtonStripHeight: CGFloat = 64

    private func followScreenshotDrag(_ event: NSEvent, in window: NSWindow) -> Bool {
        if event.type == .leftMouseDown {
            guard let model = allWindows.first(where: { $0.nsWindow === window }), let tab = model.selectedTab,
                tab.isTakingScreenshot, tab.screenshotFrame != nil, let contentView = window.contentView,
                let pageView = Self.pageView(in: contentView) else { return false }
            let point = pageView.convert(event.locationInWindow, from: nil)
            let inPage = pageView.bounds.contains(point)
            let inButtons = point.y < Self.screenshotButtonStripHeight
            Self.log("press while choosing a screenshot's area: at \(Int(point.x)),\(Int(point.y)) of the page, in it \(inPage), on the buttons' strip \(inButtons)")
            guard inPage, !inButtons else { return false }
            screenshotDrag = (tab, pageView, point)
            Self.log("screenshot drag starts on the window at \(Int(point.x)),\(Int(point.y))")
            return true
        }
        guard let drag = screenshotDrag, drag.pageView.window === window else { return false }
        let point = drag.pageView.convert(event.locationInWindow, from: nil)
        let size = drag.pageView.bounds.size
        guard size.width > 0, size.height > 0 else { return true }
        let clampX = { (x: CGFloat) in min(max(x, 0), size.width) }
        let clampY = { (y: CGFloat) in min(max(y, 0), size.height) }
        let left = min(clampX(drag.start.x), clampX(point.x)), right = max(clampX(drag.start.x), clampX(point.x))
        let top = min(clampY(drag.start.y), clampY(point.y)), bottom = max(clampY(drag.start.y), clampY(point.y))
        let unit = CGRect(x: left / size.width, y: top / size.height, width: (right - left) / size.width, height: (bottom - top) / size.height)
        let ended = event.type == .leftMouseUp
        if ended {
            screenshotDrag = nil
            Self.log("screenshot area on the window: \(Int(left)),\(Int(top)) \(Int(right - left))×\(Int(bottom - top)) of \(Int(size.width))×\(Int(size.height)) points")
        }
        drag.tab.dragScreenshotArea(unit, ended: ended)
        return true
    }

    // The page view of a window: its one LBPageView that shows.
    private static func pageView(in view: NSView) -> NSView? {
        if view is LBPageView, !view.isHiddenOrHasHiddenAncestor { return view }
        for subview in view.subviews {
            if let found = pageView(in: subview) { return found }
        }
        return nil
    }

    private override init() {
        super.init()
    }

    func install() {
        LBHub.tabOpener = self
        // NB: The page view gives Escape to the card over it when it has the keyboard; but the keyboard can be
        //     elsewhere, as in the sidebar's address field after launch, or nowhere, when the card came from a button
        //     an assistive app pressed, and Escape would then reach no one. So while the shown tab has a card over its
        //     page, Escape closes it wherever the keyboard is in the window, except in a field of the card itself,
        //     whose Escape is the card's.
        // NB: While a screenshot's area is chosen, the window's hosting view takes the presses over the page for itself,
        //     and neither the overlay's drag nor the page view gets them; so the drag is followed here, over the page
        //     but below the strip of buttons at its top, and the overlay shows it.
        // NB: The sidebar's rows have a monitor of their own for right clicks, which notes them too: whichever of the
        //     two AppKit calls first may keep the click from the other.
        secondaryClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            if event.type == .rightMouseDown || event.modifierFlags.contains(.control) {
                nonisolated(unsafe) let event = event
                MainActor.assumeIsolated { SecondaryClick.note(event) }
            }
            return event
        }
        screenshotPressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
            guard let window = event.window else { return event }
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated {
                BrowserController.shared.followScreenshotDrag(event, in: window) ? nil : event
            }
        }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                let window = event.window else { return event }
            nonisolated(unsafe) let event = event
            return MainActor.assumeIsolated {
                let responder = window.firstResponder
                let field = (responder as? NSTextView)?.delegate as? NSTextField
                let fieldID = field?.accessibilityIdentifier() ?? ""
                let inCard = ["passkey-", "permission-", "paste-"].contains { fieldID.hasPrefix($0) }
                // Escape in the sidebar's theme picker, a popover of the window, or in the window, puts the old theme back.
                if let model = BrowserController.shared.allWindows.first(where: { $0.nsWindow === window || $0.nsWindow?.childWindows?.contains(window) == true }),
                    model.editingThemeSpaceID != nil {
                    model.finishEditingTheme(keeping: false)
                    Self.log("Escape: theme picker closed")
                    return nil
                }
                guard let model = BrowserController.shared.allWindows.first(where: { $0.nsWindow === window }), let tab = model.selectedTab else {
                    Self.log("Escape: not a browser window")
                    return event
                }
                let hasCard = tab.passkeyPrompt != nil || tab.permissionPrompt != nil || tab.asksToPaste
                let responderName = responder.map { String(describing: type(of: $0)) } ?? "nothing"
                guard hasCard, !inCard else {
                    Self.log("Escape: keyboard in \(responderName)\(fieldID.isEmpty ? "" : " (\(fieldID))"), card \(hasCard), left to the window")
                    return event
                }
                let closed = tab.closePromptForEscape()
                Self.log("Escape: keyboard in \(responderName)\(fieldID.isEmpty ? "" : " (\(fieldID))"), card true, closed \(closed)")
                return closed ? nil : event
            }
        }
        // Whichever window closes, a browser window is the app's main window after it, if one is left.
        windowCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { notification in
            let closing = notification.object as? NSWindow
            DispatchQueue.main.async {
                MainActor.assumeIsolated { BrowserController.shared.browserWindowBecomesMainAgain(besides: closing) }
            }
        }
    }

    var allWindows: [WindowModel] {
        windows.compactMap(\.model)
    }

    // Whether a private window is open, or about to open (as for a private tab moved to a new window).
    var hasPrivateWindows: Bool {
        allWindows.contains(where: \.isPrivate) || pendingWindows.contains(where: \.isPrivate)
    }

    // A window opened. It takes the tabs of the first window that was asked for, if any. True if it got any.
    @discardableResult
    func register(_ window: WindowModel) -> Bool {
        Self.log("window appeared: first time \(!window.isRegistered), windows asked for \(pendingWindows.count)")
        windowDidBecomeActive(window)
        // NB: A window's view may appear more than once; only its first appearance takes a window that was asked for,
        //     or the first window would take the one opened for the session beside it, and stop being private.
        guard !window.isRegistered else { return false }
        window.isRegistered = true
        // NB: A new window has the user's Spaces, those of the window it was opened from, not a Personal of its own:
        //     ⌘N looked as if the Space had been reset on the spot, and whichever window saved last decided which
        //     Spaces the next launch had.
        let source = windows.last { $0.model != nil && $0.model !== window && $0.model?.isPrivate == false && $0.model?.isPopup == false }?.model
        guard !pendingWindows.isEmpty else {
            if let source {
                window.startWithSpaces(of: source)
            } else if !(LBHub.initialWindowIsPrivate && allWindows.count <= 1) {
                // NB: Not the launch's first window when it is to be private, which it isn't yet here.
                window.startWithSpaces(kept: SidebarStore.shared.keptSpaces)
            }
            return false
        }
        let pending = pendingWindows.removeFirst()
        Self.log("window takes a window asked for: private \(pending.isPrivate), tabs \(pending.tabs.count), sets up \(pending.setUp != nil), placement \(pending.placement.map { "\($0.width?.intValue ?? -1)×\($0.height?.intValue ?? -1) at \($0.x?.intValue ?? -1),\($0.y?.intValue ?? -1)" } ?? "none"), still waiting \(pendingWindows.count); was private \(window.isPrivate)")
        window.isPrivate = pending.isPrivate
        window.isPopup = pending.placement != nil
        window.pendingPlacement = pending.placement
        // NB: With no other window open, as when the last one was closed and one is opened or brought back, the Spaces
        //     are those kept from the window that saved last.
        if !window.isPrivate, !window.isPopup {
            if let source {
                window.startWithSpaces(of: source)
            } else {
                window.startWithSpaces(kept: SidebarStore.shared.keptSpaces)
            }
        } else if window.isPrivate, !window.isPopup, let source {
            // A private window takes no Spaces, but opens at the size of the window it was opened from, a step aside.
            window.openedFrom = source
        }
        pending.setUp?(window)
        for (index, tab) in pending.tabs.enumerated() {
            window.insert(tab, after: window.tabs.last, activate: index == 0, joinsFolder: false)
        }
        return !window.tabs.isEmpty
    }

    func unregister(_ window: WindowModel) {
        Self.log("window gone: private \(window.isPrivate), tabs \(window.tabs.count)")
        windows.removeAll { $0.model == nil || $0.model === window }
    }

    // The window the user used last moves to the end.
    func windowDidBecomeActive(_ window: WindowModel) {
        windows.removeAll { $0.model == nil || $0.model === window }
        windows.append(WeakWindowModel(model: window))
        if window.sessionWindowID != 0 {
            LBSession.windowActivated(window.sessionWindowID)
        }
    }

    // The window of that kind the user used last.
    // A window other than a browser window, such as the Task Manager, closed: the browser window the user was last in is
    // the app's main window again, as it would be had the user clicked it. AppKit leaves the app with none otherwise,
    // and assistive apps then can't find the browser.
    // The tab shown in the browser window the user was last in, which windows such as the compositor layers' follow.
    var activeBrowserTab: TabModel? {
        (windows.last { $0.model != nil })?.model?.selectedTab
    }

    // NB: The browser window used last, as windowDidBecomeActive orders them, not the frontmost as AppKit orders them:
    //     in the background, AppKit has no main window of its own and orders windows as it likes.
    func browserWindowBecomesMainAgain(besides closing: NSWindow? = nil) {
        guard let nsWindow = windows.reversed().compactMap(\.model?.nsWindow).first(where: { $0 !== closing && $0.isVisible }) else { return }
        nsWindow.makeMain()
        if NSApp.isActive {
            nsWindow.makeKey()
        }
    }

    private func lastActiveWindow(isPrivate: Bool = false) -> WindowModel? {
        windows.last { $0.model != nil && $0.model?.isPrivate == isPrivate }?.model
    }

    func window(containingTab tab: TabModel) -> WindowModel? {
        window(containing: tab.id)
    }

    private func window(containing viewID: UInt64) -> WindowModel? {
        guard viewID != 0 else { return nil }
        return allWindows.first { $0.contains(viewID: viewID) }
    }

    // MARK: Windows

    // A new window with these tabs, the first in front, or with the new tab page.
    func openWindow(with tabs: [TabModel], isPrivate: Bool = false, placement: LBWindowPlacement? = nil) {
        // NB: Pages lay out at about the size they will be shown at, rather than 0×0 until the window shows. A popup was
        //     given the size it asked for.
        if placement == nil, let current = lastActiveWindow(isPrivate: isPrivate)?.selectedTab ?? lastActiveWindow(isPrivate: !isPrivate)?.selectedTab {
            for tab in tabs {
                tab.matchViewport(of: current)
            }
        }
        pendingWindows.append(PendingWindow(tabs: tabs, isPrivate: isPrivate, placement: placement))
        Self.log("window asked for: tabs \(tabs.count), private \(isPrivate), placement \(placement != nil), waiting \(pendingWindows.count), can open \(openWindow != nil)")
        openWindow?()
    }

    // ⌘N, and ⇧⌘N for a private window.
    func openNewWindow(isPrivate: Bool = false) {
        openWindow(with: [], isPrivate: isPrivate)
    }

    private func openTabsWithoutWindow(_ tabs: [TabModel], isPrivate: Bool) {
        if let index = pendingWindows.firstIndex(where: { $0.collectsTabsWithoutWindow && $0.isPrivate == isPrivate }) {
            pendingWindows[index].tabs.append(contentsOf: tabs)
            return
        }
        pendingWindows.append(PendingWindow(tabs: tabs, isPrivate: isPrivate, collectsTabsWithoutWindow: true))
        openWindow?()
    }

    // Moves a tab to another window, at a place in its active Space's list (or at the end), and shows it there.
    // A tab only moves between windows of the same kind, private or not.
    func move(_ tab: TabModel, to destination: WindowModel, at index: Int? = nil) {
        guard let source = window(containing: tab.id), tab.isPrivate == destination.isPrivate else { return }
        if source === destination {
            if let index {
                destination.moveTab(tab, toListIndex: index)
            }
            destination.select(tab)
            return
        }
        // NB: Recorded before the source window may close, left without tabs, so the store doesn't close the tab with it.
        if tab.sessionWindowID != 0 {
            let windowID = destination.recordedSessionWindowID()
            LBSession.tabMoved(tab.sessionTab, toWindow: windowID, at: index ?? destination.tabs.count)
            tab.sessionWindowID = windowID
        }
        source.detach(tab)
        // NB: Its Space is the source window's, so it goes in the destination's active Space, the one it was dropped
        //     in, even where the destination has a Space of the same ID; insert then finds it one of its container if
        //     that one isn't.
        if !tab.isPinned {
            tab.spaceID = destination.activeSpaceID
            tab.folderID = nil
        }
        destination.insert(tab, after: destination.tabs.last, activate: true, joinsFolder: false)
        if let index {
            destination.moveTab(tab, toListIndex: index)
        }
        Self.log("tab moved to another window: in its list \(destination.listTabs.contains { $0.id == tab.id }), in the active Space \(tab.spaceID == destination.activeSpaceID), shown \(destination.selectedTabID == tab.id), source left \(source.tabs.count)")
        destination.nsWindow?.makeKeyAndOrderFront(nil)
    }

    // Moves a tab out of its window into a new one.
    func moveToNewWindow(_ tab: TabModel) {
        BrowserController.log("move to new window: tab \(tab.id), in a window \(window(containing: tab.id) != nil), can open windows \(openWindow != nil)")
        guard let source = window(containing: tab.id) else { return }
        // NB: The new window is in the store before the old one may close, left without tabs.
        var windowID: Int64 = 0
        if tab.sessionWindowID != 0 {
            windowID = LBSession.windowOpened()
            LBSession.tabMoved(tab.sessionTab, toWindow: windowID, at: 0)
            tab.sessionWindowID = windowID
        }
        source.detach(tab)
        openWindow(with: [tab], isPrivate: tab.isPrivate)
        if windowID != 0, !pendingWindows.isEmpty {
            pendingWindows[pendingWindows.count - 1].setUp = { $0.adoptSessionWindowID(windowID) }
        }
    }

    // MARK: Session

    // The windows the last run left open, the frontmost last, which opens last and so stays in front. The first goes in
    // the window that is open. The URLs the launch was given open at the end of the frontmost one, which shows the first.
    // The private window a launch asked for, which stays in front of the session's windows that open after it.
    weak var launchFrontWindow: WindowModel?

    func restore(_ plan: [LBSessionWindow], into first: WindowModel?, urls: [URL]) {
        let openURLs: (WindowModel) -> Void = { window in
            for (index, url) in urls.enumerated() {
                window.openNewTab(url: url, activate: index == 0)
            }
        }
        for (index, saved) in plan.enumerated() {
            let isFrontmost = index == plan.count - 1
            let setUp: (WindowModel) -> Void = { [weak self] window in
                window.restore(saved)
                if isFrontmost {
                    openURLs(window)
                    // NB: A private window the launch asked for opened first; the session's windows go behind it.
                    if let front = self?.launchFrontWindow {
                        self?.launchFrontWindow = nil
                        self?.keepLaunchWindowInFront(front, over: window)
                    }
                }
            }
            if index == 0, let first {
                setUp(first)
            } else {
                pendingWindows.append(PendingWindow(tabs: [], setUp: setUp))
                // NB: Not while the first window is still appearing, which may drop the request.
                DispatchQueue.main.async { [weak self] in self?.openWindow?() }
            }
        }
    }

    // NB: The session's window may not be on screen yet when it is set up, and would come in front of the launch's
    //     private window as it shows; so this waits for it. The launch's window is then made key even while the app is
    //     inactive, as when opened in the background: that activates nothing and raises it over no other app's windows,
    //     but makes it the app's key and main window, first of the app's own, so it is the one that comes forward as the
    //     user switches to the app. Not orderFrontRegardless, which would put a background launch over what the user is
    //     working in. The session's window may still settle in
    //     front once it fills with its tabs, so this looks again a moment later, while the user has not yet switched to
    //     the app.
    private func keepLaunchWindowInFront(_ front: WindowModel, over window: WindowModel, attempt: Int = 0, settled: Bool = false) {
        let again = { [weak self, weak front, weak window] (delay: Double, settled: Bool) in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let front, let window else { return }
                self?.keepLaunchWindowInFront(front, over: window, attempt: attempt + 1, settled: settled)
            }
        }
        guard let frontWindow = front.nsWindow, let behind = window.nsWindow, behind.isVisible, frontWindow.isVisible else {
            if attempt < 50 {
                again(0.04, settled)
            }
            return
        }
        if settled, NSApp.isActive || (frontWindow.isKeyWindow && NSApp.orderedWindows.first === frontWindow) {
            Self.log("launch window still in front: private \(front.isPrivate), key \(frontWindow.isKeyWindow), frontmost \(NSApp.orderedWindows.first === frontWindow)")
            return
        }
        behind.order(.below, relativeTo: frontWindow.windowNumber)
        frontWindow.makeKeyAndOrderFront(nil)
        Self.log("launch window in front: private \(front.isPrivate), tabs \(front.tabs.count), key \(frontWindow.isKeyWindow), frontmost \(NSApp.orderedWindows.first === frontWindow), waited \(attempt), settled \(settled)")
        if !settled {
            again(0.3, true)
        }
    }

    // ⇧⌘T: the tab closed last goes back where it was (or in the window the user is in), and a closed window opens again.
    // Nothing from a private window was kept, so from one this reopens into the normal window used last.
    func reopenClosed(from current: WindowModel?) {
        guard let unit = LBSession.takeMostRecentlyClosed() else { return }
        let normalWindows = allWindows.filter { !$0.isPrivate }
        let source = unit.sourceWindowID != 0 ? normalWindows.first { $0.sessionWindowID == unit.sourceWindowID } : nil
        let target = source ?? (current?.isPrivate == false ? current : nil) ?? lastActiveWindow()
        guard !unit.wasWindow, let target else {
            pendingWindows.append(PendingWindow(tabs: [], setUp: { $0.reopen(unit, at: 0) }))
            openWindow?()
            return
        }
        let index = source != nil && unit.sourceTabIndex >= 0 ? unit.sourceTabIndex : target.tabs.count
        target.reopen(unit, at: index)
        target.nsWindow?.makeKeyAndOrderFront(nil)
    }

    // The offer's Restore button: the windows the last run left open open again, the first in the window that offered
    // them (in place of the start page it opened with).
    func restoreUnexpectedlyClosed(into window: WindowModel) {
        let unitIDs = window.unexpectedlyClosedUnitIDs
        window.unexpectedlyClosedUnitIDs = []
        let units = unitIDs.compactMap { LBSession.takeClosedUnit($0) }
        for (index, unit) in units.enumerated() {
            if index == 0 {
                // NB: The restored tabs take over a window that only shows the page it opened with.
                let opensWith = [LBHub.newTabPageURL.absoluteString, "about:welcome", "about:blank"]
                let startPage = window.tabs.count == 1 && opensWith.contains(window.tabs[0].url?.absoluteString ?? "about:blank") ? window.tabs[0] : nil
                window.reopen(unit, at: window.tabs.count)
                if let startPage {
                    window.close(startPage, keepForReopening: false)
                }
            } else {
                pendingWindows.append(PendingWindow(tabs: [], setUp: { $0.reopen(unit, at: 0) }))
                openWindow?()
            }
        }
    }

    func tab(withID viewID: UInt64) -> TabModel? {
        window(containing: viewID)?.tabs.first { $0.id == viewID }
    }

    // MARK: Quitting

    // Asks each window's pages whether the app may quit, one window after the other. Calls back once.
    func runQuitPreflight(_ completion: @escaping (Bool) -> Void) {
        checkNextWindow(allWindows[...], completion: completion)
    }

    private func checkNextWindow(_ remaining: ArraySlice<WindowModel>, completion: @escaping (Bool) -> Void) {
        guard let window = remaining.first else {
            completion(true)
            return
        }
        window.runClosePreflight { [weak self] approved in
            guard approved, let self else {
                completion(false)
                return
            }
            self.checkNextWindow(remaining.dropFirst(), completion: completion)
        }
    }

    // Closes every window's pages, as the app quits. False if there were none.
    func closeAllPages() -> Bool {
        var closedAny = false
        for window in allWindows where !window.tabs.isEmpty {
            window.closeAllTabs()
            closedAny = true
        }
        return closedAny
    }

    // Whether any page might ask before the app quits.
    var anyPageNeedsBeforeUnloadCheck: Bool {
        allWindows.contains { $0.tabs.contains { $0.needsBeforeUnloadCheck } }
    }

    // MARK: LBTabOpener

    nonisolated func open(_ tab: LBTab, activate: Bool, sourceViewID: UInt64) {
        MainActor.assumeIsolated {
            let model = TabModel(tab: tab)
            let sourceWindow = window(containing: sourceViewID).flatMap { $0.isPrivate == model.isPrivate ? $0 : nil }
            guard let window = sourceWindow ?? lastActiveWindow(isPrivate: model.isPrivate) else {
                openTabsWithoutWindow([model], isPrivate: model.isPrivate)
                return
            }
            let source = window.tabs.first { $0.id == sourceViewID }
            window.insert(model, after: source ?? window.selectedTab, activate: activate)
        }
    }

    nonisolated func openNewTab(with urls: [URL]) {
        MainActor.assumeIsolated {
            guard let window = lastActiveWindow() else {
                var tabs: [TabModel] = []
                for url in urls {
                    if let tab = TabModel() {
                        tab.load(url)
                        tabs.append(tab)
                    }
                }
                openTabsWithoutWindow(tabs, isPrivate: false)
                return
            }
            if urls.isEmpty {
                window.composeNewTab()
                return
            }
            for url in urls {
                window.openNewTab(url: url, activate: true)
            }
        }
    }

    nonisolated func activateOrOpenTab(with url: URL) {
        MainActor.assumeIsolated {
            // NB: Only normal windows: what comes from outside the app doesn't go in a private one.
            for window in allWindows where !window.isPrivate {
                if let tab = window.tabs.first(where: { $0.url == url }) {
                    window.select(tab)
                    return
                }
            }
            openNewTab(with: [url])
        }
    }

    nonisolated func openWindow(with tabs: [LBTab], isPrivate: Bool, placement: LBWindowPlacement?) {
        MainActor.assumeIsolated {
            openWindow(with: tabs.map { TabModel(tab: $0) }, isPrivate: isPrivate, placement: placement)
        }
    }
    nonisolated func showTab(withViewID viewID: UInt64) {
        MainActor.assumeIsolated {
            guard let window = window(containing: viewID), let tab = window.tabs.first(where: { $0.id == viewID }) else { return }
            window.select(tab)
            NSApp.activate()
            window.nsWindow?.makeKeyAndOrderFront(nil)
        }
    }

    // Links and files other apps and Finder open with the browser while it runs (LAD-42), as the Qt frontend's
    // on_open_file: a tab of the normal window used last, in front, or a new window.
    func openExternalURLs(_ urls: [URL]) {
        // NB: The normal window in front, which is the one the user last used, if the app has been used since it
        //     launched; while it hasn't, as when opened in the background, no window has become active, and the one
        //     registered last may be one the session restored behind it, of other Spaces.
        let front = normalWindowsFrontFirst.first
        Self.log("links from another app: \(urls.count), a normal window \(lastActiveWindow(isPrivate: false) != nil), front \(front != nil), same \(front === lastActiveWindow(isPrivate: false))")
        guard !urls.isEmpty else { return }
        guard let window = front ?? lastActiveWindow(isPrivate: false) else {
            let tabs = urls.compactMap { url -> TabModel? in
                guard let tab = TabModel(isPrivate: false) else { return nil }
                tab.load(url)
                return tab
            }
            openWindow(with: tabs, isPrivate: false)
            NSApp.activate()
            return
        }
        var shownWindow = window
        for url in urls {
            // NB: Spaces are each window's own, so a site whose rule names a Space this window hasn't goes to the
            //     window that has it.
            let target = SiteRules.site(of: url).flatMap { site in
                window.space(forSiteRuleOf: site) == nil ? windowWithSpace(forSiteRuleOf: site) : nil
            } ?? window
            target.openExternalURL(url)
            shownWindow = target
        }
        NSApp.activate()
        shownWindow.nsWindow?.makeKeyAndOrderFront(nil)
    }

    // The app's normal browser windows, the one in front first.
    var normalWindowsFrontFirst: [WindowModel] {
        let browserWindows = allWindows.filter { !$0.isPrivate && !$0.isPopup }
        let ordered = NSApp.orderedWindows.compactMap { nsWindow in browserWindows.first { $0.nsWindow === nsWindow } }
        return ordered + browserWindows.filter { window in !ordered.contains { $0 === window } }
    }

    // The window in front of those that have the Space a site's rule names, if any does.
    func windowWithSpace(forSiteRuleOf site: String) -> WindowModel? {
        normalWindowsFrontFirst.first { $0.space(forSiteRuleOf: site) != nil }
    }

    // NB: The site opens in the notification's own session: a private notification never lands in a normal window.
    nonisolated func openURL(fromNotification url: URL, viewID: UInt64, isPrivate: Bool) {
        MainActor.assumeIsolated {
            let window = window(containing: viewID).flatMap { $0.isPrivate == isPrivate ? $0 : nil } ?? lastActiveWindow(isPrivate: isPrivate)
            guard let window else {
                guard let tab = TabModel(isPrivate: isPrivate) else { return }
                tab.load(url)
                openWindow(with: [tab], isPrivate: isPrivate)
                return
            }
            // NB: Never in the active Space's container: a page that isn't in one notified. The tab goes to a Space
            //     without one, as a container's notification goes to its own, which the Hub opens.
            guard let tab = TabModel(isPrivate: isPrivate) else { return }
            if let selectedTab = window.selectedTab {
                tab.matchViewport(of: selectedTab)
            }
            tab.load(url)
            window.insert(tab, after: window.tabs.last, activate: true, joinsFolder: false)
            NSApp.activate()
            window.nsWindow?.makeKeyAndOrderFront(nil)
        }
    }
}

// The system's color panel, while a page's <input type=color> uses it. There is one panel for the app, so a page that
// asks while another uses it takes it over, and the other gets the color it shows.
@MainActor
final class ColorPanelSession: NSObject {
    static let shared = ColorPanelSession()
    private weak var tab: TabModel?
    private var closeObserver: NSObjectProtocol?

    func begin(for tab: TabModel, color: NSColor) {
        finish()
        self.tab = tab
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.setTarget(nil)
        panel.color = color
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged(_:)))
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        // NB: Not orderFrontRegardless or makeKey: the panel shows without bringing the app forward.
        panel.orderFront(nil)
    }

    @objc private func colorChanged(_ sender: NSColorPanel) {
        tab?.updateColorPicker(sender.color, closed: false)
    }

    private func finish() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        closeObserver = nil
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.setAction(nil)
        tab?.updateColorPicker(panel.color, closed: true)
        tab = nil
    }
}

// Where the last right click was, in its window's content from the top left. A menu's Edit Theme opens the theme picker
// from there, as Zen's does, rather than from one place in the sidebar.
@MainActor
enum SecondaryClick {
    private static var last: (windowNumber: Int, point: CGPoint)?

    static func note(_ event: NSEvent) {
        guard let window = event.window, let content = window.contentView else { return }
        var point = content.convert(event.locationInWindow, from: nil)
        if !content.isFlipped {
            point.y = content.bounds.height - point.y
        }
        last = (window.windowNumber, point)
    }

    // The click, once: what asks for the picker another way afterwards gets none.
    static func take(in window: NSWindow?) -> CGPoint? {
        defer { last = nil }
        guard let last, let window, last.windowNumber == window.windowNumber else { return nil }
        return last.point
    }
}
