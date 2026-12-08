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

    // The address field is open to type the URL of a new tab into, as after ⌘T. Return opens the tab; leaving the
    // field without doing so opens nothing.
    var isComposingNewTab = false
    // Counts the requests to put the keyboard in the address field, which the sidebar follows.
    private(set) var addressFieldFocusRequests = 0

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
        guard let tab = TabModel() else { return false }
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
        guard let tab = TabModel() else { return nil }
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
        closeUnpinnedTabs()
        BrowserController.shared.unregister(self)
    }
}

// Opens the tabs the engine asks for in the app's windows: a link opened in a new tab goes in the window of the tab it
// was opened from, and anything else in the window the user used last.
@MainActor
final class BrowserController: NSObject, LBTabOpener {
    static let shared = BrowserController()

    // The windows, the one the user used last at the end.
    private var windows: [WeakWindowModel] = []
    // What the engine asked to open while no window was open, for the next window to open.
    private var tabsAwaitingWindow: [(tab: LBTab, activate: Bool)] = []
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

    func register(_ window: WindowModel) {
        windows.removeAll { $0.model == nil || $0.model === window }
        windows.append(WeakWindowModel(model: window))
        let waiting = tabsAwaitingWindow
        tabsAwaitingWindow.removeAll()
        for (tab, activate) in waiting {
            window.insert(TabModel(tab: tab), after: window.tabs.last, activate: activate)
        }
    }

    func unregister(_ window: WindowModel) {
        windows.removeAll { $0.model == nil || $0.model === window }
    }

    // The window the user used last moves to the end.
    func windowDidBecomeActive(_ window: WindowModel) {
        register(window)
    }

    private var lastActiveWindow: WindowModel? {
        windows.last { $0.model != nil }?.model
    }

    private func window(containing viewID: UInt64) -> WindowModel? {
        guard viewID != 0 else { return nil }
        return windows.compactMap(\.model).first { $0.contains(viewID: viewID) }
    }

    // MARK: LBTabOpener

    nonisolated func open(_ tab: LBTab, activate: Bool, sourceViewID: UInt64) {
        MainActor.assumeIsolated {
            guard let window = window(containing: sourceViewID) ?? lastActiveWindow else {
                tabsAwaitingWindow.append((tab, activate))
                openWindow?()
                return
            }
            let source = window.tabs.first { $0.id == sourceViewID }
            window.insert(TabModel(tab: tab), after: source ?? window.selectedTab, activate: activate)
        }
    }

    nonisolated func openNewTab(with urls: [URL]) {
        MainActor.assumeIsolated {
            guard let window = lastActiveWindow else {
                for url in urls {
                    if let tab = LBTab.open() {
                        tab.load(url)
                        tabsAwaitingWindow.append((tab, true))
                    }
                }
                openWindow?()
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
            for window in windows.compactMap(\.model) {
                if let tab = window.tabs.first(where: { $0.url == url }) {
                    window.select(tab)
                    return
                }
            }
            openNewTab(with: [url])
        }
    }
}
