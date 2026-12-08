/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import Observation

// One browser window's tabs, in the order the sidebar lists them, and which of them the window shows.
@Observable
@MainActor
final class WindowModel {
    private(set) var tabs: [TabModel] = []
    private(set) var selectedTabID: UInt64?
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
            }
        }
    }
    // The new tab page a new window opened with, which takes what is typed while the address field is still open for it.
    private weak var startTab: TabModel?
    // Counts the requests to put the keyboard in the address field, which the sidebar follows.
    private(set) var addressFieldFocusRequests = 0

    // The AppKit window this model's view is in, once it is on screen.
    weak var nsWindow: NSWindow? {
        didSet {
            applyPendingPlacement()
            applyPendingSessionGeometry()
            // NB: Once the window is on screen, so a window that is never moved still comes back where it was.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.recordGeometry() }
            }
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

    // The pinned tiles come first in the list, in the grid's order; the tabs of the sidebar's list follow.
    var pinnedTabs: [TabModel] { Array(tabs.prefix { $0.isPinned }) }
    var listTabs: [TabModel] { Array(tabs.drop { $0.isPinned }) }
    var pinnedCount: Int { tabs.prefix { $0.isPinned }.count }
    // The tab of the list shown last, which shows again when a tile is closed.
    private var lastListTabID: UInt64?

    var selectedTab: TabModel? {
        guard let selectedTabID else { return nil }
        return tabs.first { $0.id == selectedTabID }
    }

    func contains(viewID: UInt64) -> Bool {
        tabs.contains { $0.id == viewID }
    }

    // MARK: Opening tabs

    // Puts the keyboard in the address field, to type a new tab's URL into.
    func composeNewTab() {
        isComposingNewTab = true
        addressFieldFocusRequests += 1
    }

    // Puts the keyboard in the address field, to type over the current tab's URL.
    func focusAddressField() {
        isComposingNewTab = false
        addressFieldFocusRequests += 1
    }

    // A new window (⌘N) opens on the new tab page, with the keyboard in the address field, as in other browsers. What is
    // typed then loads in that tab rather than in another.
    func openStartPage() {
        guard let tab = openNewTab(url: LBHub.newTabPageURL) else { return }
        composeNewTab()
        startTab = tab
    }

    // Opens what was typed into the address field after ⌘T in a new tab, in front. False if it isn't a URL or search.
    func openNewTab(userInput: String) -> Bool {
        if let startTab, startTab.id == selectedTabID, contains(viewID: startTab.id) {
            guard startTab.load(userInput: userInput) else { return false }
            isComposingNewTab = false
            return true
        }
        guard let tab = TabModel(isPrivate: isPrivate) else { return false }
        guard tab.load(userInput: userInput) else {
            tab.close()
            return false
        }
        insert(tab, after: selectedTab, activate: true)
        isComposingNewTab = false
        return true
    }

    // Opens a new tab with the URL at the end of the list, in front or behind.
    @discardableResult
    func openNewTab(url: URL, activate: Bool = true) -> TabModel? {
        guard let tab = TabModel(isPrivate: isPrivate) else { return nil }
        if let selectedTab {
            tab.matchViewport(of: selectedTab)
        }
        tab.load(url)
        insert(tab, after: tabs.last, activate: activate)
        return tab
    }

    // Puts a tab in the list after another (or at the end), and shows it if asked. A tab opened behind the current
    // one loads without taking the window or the keyboard.
    func insert(_ tab: TabModel, after previous: TabModel?, activate: Bool) {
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
        tab.onCloseRequest = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.close(tab)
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

        var index = tabs.endIndex
        if let previous, let previousIndex = tabs.firstIndex(where: { $0.id == previous.id }) {
            // NB: Tabs a tab opens go after it, and after the tabs it opened before them, as in other browsers.
            index = previousIndex + 1
        }
        // NB: Tiles stay at the start, before the list.
        index = tab.isPinned ? min(index, pinnedCount) : max(index, pinnedCount)
        tabs.insert(tab, at: index)
        let shows = activate || selectedTabID == nil
        recordInSession(tab, at: index, active: shows)
        if shows {
            select(tab)
        }
    }

    // Puts a tab at a place in the list, as a reopened tab goes back where it was.
    func insert(_ tab: TabModel, at index: Int, activate: Bool) {
        insert(tab, after: tabs.last, activate: activate)
        moveTab(tab, toIndex: index)
    }

    // MARK: Switching tabs

    func select(_ tab: TabModel) {
        guard contains(viewID: tab.id) else { return }
        selectedTabID = tab.id
        isComposingNewTab = false
        if !tab.isPinned {
            lastListTabID = tab.id
        }
        if tab.sessionWindowID != 0 {
            LBSession.activeTabChanged(tab.sessionTab)
        }
    }

    // ⌘1 to ⌘8 show the tab of that number, and ⌘9 the last one, as in other browsers.
    func selectTab(number: Int) {
        guard !tabs.isEmpty else { return }
        let index = number >= 9 ? tabs.count - 1 : number - 1
        guard tabs.indices.contains(index) else { return }
        select(tabs[index])
    }

    // ⌃Tab and ⌃⇧Tab, around the list.
    func selectNextTab(by offset: Int) {
        guard !tabs.isEmpty else { return }
        guard let selectedTabID, let index = tabs.firstIndex(where: { $0.id == selectedTabID }) else {
            select(tabs[0])
            return
        }
        let count = tabs.count
        select(tabs[((index + offset) % count + count) % count])
    }

    // Reorders the sidebar's list, by places in the list (after the tiles).
    func moveListTabs(fromOffsets source: IndexSet, toOffset destination: Int) {
        let offset = pinnedCount
        tabs.move(fromOffsets: IndexSet(source.map { $0 + offset }), toOffset: destination + offset)
        recordTabOrder()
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

    // MARK: Pinned tiles

    // The tab becomes a tile, after the others, pinned at the address it is on.
    func pin(_ tab: TabModel) {
        guard !tab.isPinned, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        tab.pinnedURL = tab.url ?? LBHub.newTabPageURL
        tabs.insert(tab, at: pinnedCount)
        recordPinned(tab)
    }

    // The tile becomes a tab again, at the top of the list.
    func unpin(_ tab: TabModel) {
        guard tab.isPinned, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        tab.pinnedURL = nil
        tabs.insert(tab, at: pinnedCount)
        lastListTabID = tab.id == selectedTabID ? tab.id : lastListTabID
        recordPinned(tab)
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
        tabs.remove(at: index)
        beforeUnloadPrompts.removeAll { prompt in
            guard prompt.tabID == tab.id else { return false }
            prompt.answer(true)
            return true
        }
        if wasSelected {
            selectedTabID = nil
            if !tabs.isEmpty {
                select(tabs[min(index, tabs.count - 1)])
            }
        }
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
        tabs.remove(at: index)
        // NB: ⇧⌘T opens it again, with its history.
        if tab.sessionWindowID != 0 {
            LBSession.tabClosed(tab.sessionTab, keepForReopening: keepForReopening)
            tab.sessionWindowID = 0
        }
        tab.close()
        if wasSelected {
            selectedTabID = nil
            if !tabs.isEmpty {
                select(tabs[min(index, tabs.count - 1)])
            }
        }        // A popup's window goes with its page.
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
        beforeUnloadPrompts.removeFirst().answer(leave)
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
        sessionWindowID = saved.sessionWindowID
        pendingSessionGeometry = saved.geometry
        applyPendingSessionGeometry()
        var shown: TabModel?
        for (index, savedTab) in saved.tabs.enumerated() {
            guard let tab = TabModel() else { continue }
            LBSession.restore(tab.sessionTab, from: savedTab)
            tab.sessionWindowID = sessionWindowID
            if savedTab.pinned {
                tab.pinnedURL = SidebarStore.shared.pinnedURL(forSessionTab: savedTab.sessionTabID) ?? savedTab.url
            }
            insert(tab, after: tabs.last, activate: false)
            if index == saved.activeTabIndex {
                shown = tab
            }
        }
        if let shown {
            select(shown)
        }
    }

    // Opens the tabs of a closed tab or window from the session store, from a place in the list.
    func reopen(_ unit: LBReopenedUnit, at startIndex: Int) {
        let windowID = recordedSessionWindowID()
        if unit.wasWindow, let geometry = unit.geometry {
            pendingSessionGeometry = geometry
            applyPendingSessionGeometry()
        }
        var index = min(max(startIndex, 0), tabs.count)
        var shown: TabModel?
        for unitIndex in 0..<unit.tabCount {
            guard let bridgeTab = LBSession.openTab(unitIndex, of: unit, inWindow: windowID, at: index) else { continue }
            let tab = TabModel(tab: bridgeTab)
            tab.sessionWindowID = windowID
            insert(tab, at: index, activate: false)
            if unitIndex == unit.activeTabIndex || shown == nil {
                shown = tab
            }
            index += 1
        }
        if let shown {
            select(shown)
        }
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
    func closeUnpinnedTabs() {
        let closing = listTabs
        for tab in closing where tab.sessionWindowID != 0 {
            LBSession.tabClosed(tab.sessionTab, keepForReopening: true)
            tab.sessionWindowID = 0
        }
        tabs.removeAll { !$0.isPinned }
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
    // Opens a window, from SwiftUI's environment, once a window has given it.
    var openWindow: (() -> Void)?

    private struct WeakWindowModel {
        weak var model: WindowModel?
    }

    private override init() {
        super.init()
    }

    func install() {
        LBHub.tabOpener = self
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
        windowDidBecomeActive(window)
        guard !pendingWindows.isEmpty else { return false }
        let pending = pendingWindows.removeFirst()
        window.isPrivate = pending.isPrivate
        window.isPopup = pending.placement != nil
        window.pendingPlacement = pending.placement
        pending.setUp?(window)
        for (index, tab) in pending.tabs.enumerated() {
            window.insert(tab, after: window.tabs.last, activate: index == 0)
        }
        return !window.tabs.isEmpty
    }

    func unregister(_ window: WindowModel) {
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

    // Moves a tab to another window, at a place in its list (or at the end), and shows it there.
    // A tab only moves between windows of the same kind, private or not.
    func move(_ tab: TabModel, to destination: WindowModel, at index: Int? = nil) {
        guard let source = window(containing: tab.id), tab.isPrivate == destination.isPrivate else { return }
        if source === destination {
            if let index {
                destination.moveTab(tab, toIndex: index)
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
        destination.insert(tab, after: destination.tabs.last, activate: true)
        if let index {
            destination.moveTab(tab, toIndex: index)
        }
        destination.nsWindow?.makeKeyAndOrderFront(nil)
    }

    // Moves a tab out of its window into a new one.
    func moveToNewWindow(_ tab: TabModel) {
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
    func restore(_ plan: [LBSessionWindow], into first: WindowModel?, urls: [URL]) {
        let openURLs: (WindowModel) -> Void = { window in
            for (index, url) in urls.enumerated() {
                window.openNewTab(url: url, activate: index == 0)
            }
        }
        for (index, saved) in plan.enumerated() {
            let isFrontmost = index == plan.count - 1
            let setUp: (WindowModel) -> Void = { window in
                window.restore(saved)
                if isFrontmost {
                    openURLs(window)
                }
            }
            if index == 0, let first {
                setUp(first)
            } else {
                pendingWindows.append(PendingWindow(tabs: [], setUp: setUp))
                openWindow?()
            }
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
}
