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
    var isComposingNewTab = false
    // Counts the requests to put the keyboard in the address field, which the sidebar follows.
    private(set) var addressFieldFocusRequests = 0

    // The AppKit window this model's view is in, once it is on screen.
    weak var nsWindow: NSWindow? {
        didSet { applyPendingPlacement() }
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

    // Opens what was typed into the address field after ⌘T in a new tab, in front. False if it isn't a URL or search.
    func openNewTab(userInput: String) -> Bool {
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
        tabs.insert(tab, at: index)
        if activate || selectedTabID == nil {
            select(tab)
        }
    }

    // MARK: Switching tabs

    func select(_ tab: TabModel) {
        guard contains(viewID: tab.id) else { return }
        selectedTabID = tab.id
        isComposingNewTab = false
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

    func moveTabs(fromOffsets source: IndexSet, toOffset destination: Int) {
        tabs.move(fromOffsets: source, toOffset: destination)
    }

    // Puts a tab that is in this window at another place in the list.
    func moveTab(_ tab: TabModel, toIndex destination: Int) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.move(fromOffsets: IndexSet(integer: index), toOffset: min(max(destination, 0), tabs.count))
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
    func close(_ tab: TabModel) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasSelected = tab.id == selectedTabID
        tabs.remove(at: index)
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
        guard tab.needsBeforeUnloadCheck else {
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

    // The Clear button: closes every tab that isn't pinned.
    // FIXME: Keep pinned tabs, once there are any (LAD-48).
    func closeUnpinnedTabs() {
        let closing = tabs
        tabs.removeAll()
        selectedTabID = nil
        for tab in closing {
            tab.close()
        }
    }

    // The window closed: its pages stop running.
    func windowDidClose() {
        let prompts = beforeUnloadPrompts
        beforeUnloadPrompts.removeAll()
        for prompt in prompts {
            prompt.answer(true)
        }
        closeUnpinnedTabs()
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
        for (index, tab) in pending.tabs.enumerated() {
            window.insert(tab, after: window.tabs.last, activate: index == 0)
        }
        return !pending.tabs.isEmpty
    }

    func unregister(_ window: WindowModel) {
        windows.removeAll { $0.model == nil || $0.model === window }
    }

    // The window the user used last moves to the end.
    func windowDidBecomeActive(_ window: WindowModel) {
        windows.removeAll { $0.model == nil || $0.model === window }
        windows.append(WeakWindowModel(model: window))
    }

    // The window of that kind the user used last.
    private func lastActiveWindow(isPrivate: Bool = false) -> WindowModel? {
        windows.last { $0.model != nil && $0.model?.isPrivate == isPrivate }?.model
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
        source.detach(tab)
        openWindow(with: [tab], isPrivate: tab.isPrivate)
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
