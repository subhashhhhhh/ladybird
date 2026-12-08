/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import Observation

// One tab, as SwiftUI views see it. Mirrors an LBTab's properties, and is refreshed whenever the engine changes them.
@Observable
@MainActor
final class TabModel: Identifiable {
    private(set) var title = ""
    private(set) var url: URL?
    private(set) var siteForDisplay = ""
    private(set) var isLoading = false
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var zoomLevel = 1.0
    private(set) var favicon: NSImage?

    // How many times the engine told this tab about a change. For tests and the debug card.
    private(set) var changeCount = 0

    let viewID: UInt64
    // A private tab's cookies, storage and history stay apart, and go when the private session ends.
    let isPrivate: Bool
    private let tab: LBTab
    // For the page view, which shows this tab's page.
    var bridgeTab: LBTab? { tab.isClosed ? nil : tab }
    // For the session store (LBSession), which keeps the tab by its LBTab.
    var sessionTab: LBTab { tab }
    // The window the session store has the tab in, 0 if it doesn't keep the tab (as a private one).
    var sessionWindowID: Int64 = 0

    // The Space of the window the tab is listed in. Nil for a tile, which every Space shows.
    var spaceID: String?
    // A pinned tile's address: the URL it had when it was pinned, which it can go back to. Nil for a tab in the list.
    var pinnedURL: URL?
    var isPinned: Bool { pinnedURL != nil }
    // The tile's page is on another site than the one it was pinned at, so the sidebar offers to go back.
    var hasLeftPinnedSite: Bool {
        guard let pinnedURL, let url else { return false }
        return !LBEnvironment.isURL(url, sameSiteAs: pinnedURL)
    }

    nonisolated var id: UInt64 { viewID }

    // What the page asks of its tab's window: to show the tab, or to close it (window.close()).
    var onActivateRequest: (() -> Void)?
    var onCloseRequest: (() -> Void)?
    // The page asks whether to leave it (beforeunload). The window asks the user and answers once: true to leave.
    var onBeforeUnloadRequest: ((@escaping (Bool) -> Void) -> Void)?

    // A new, blank tab. Nil if the Hub isn't connected.
    convenience init?(isPrivate: Bool = false) {
        guard let tab = LBTab.openPrivateTab(isPrivate) else { return nil }
        self.init(tab: tab)
    }

    // A tab the engine opened, as for a link opened in a new tab.
    init(tab: LBTab) {
        self.tab = tab
        self.viewID = tab.viewID
        self.isPrivate = tab.isPrivate
        refresh()
        // NB: LBTab calls these on the main thread, from the engine's event loop inside the main run loop.
        tab.onChange = { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        tab.onActivateRequest = { [weak self] in
            MainActor.assumeIsolated { self?.onActivateRequest?() }
        }
        tab.onCloseRequest = { [weak self] in
            MainActor.assumeIsolated { self?.onCloseRequest?() }
        }
        tab.onBeforeUnloadRequest = { [weak self] answer in
            MainActor.assumeIsolated {
                guard let handler = self?.onBeforeUnloadRequest else {
                    answer(true)
                    return
                }
                handler(answer)
            }
        }
    }

    // Whether closing the page may need the user's word, as it listens for beforeunload.
    var needsBeforeUnloadCheck: Bool { tab.needsBeforeUnloadCheck }

    // Asks the page (and through it, maybe the user) whether it may close. Calls back once.
    func requestClosePreflight(_ completion: @escaping (Bool) -> Void) {
        tab.requestClosePreflight { mayClose in
            MainActor.assumeIsolated { completion(mayClose) }
        }
    }

    // The name the tab goes by in the sidebar and the window's title.
    var displayTitle: String {
        if !title.isEmpty { return title }
        if !siteForDisplay.isEmpty { return siteForDisplay }
        return "New Tab"
    }

    func matchViewport(of other: TabModel) {
        guard let otherTab = other.bridgeTab else { return }
        tab.matchViewport(of: otherTab)
    }

    // Loads what was typed into the address field. False if it isn't a URL or something to make one of.
    @discardableResult
    func load(userInput: String) -> Bool {
        tab.loadUserInput(userInput)
    }

    // Closes the page now, so it stops running. The window calls this when it closes: SwiftUI may keep the window's
    // state, and with it this model, for a while after.
    func close() {
        tab.close()
        refresh()
    }

    var isClosed: Bool { tab.isClosed }

    func load(_ url: URL) { tab.load(url) }
    func goBack() { tab.goBack() }
    func goForward() { tab.goForward() }
    func reload() { tab.reload() }
    func stopLoading() { tab.stopLoading() }
    func zoomIn() { tab.zoomIn() }
    func zoomOut() { tab.zoomOut() }
    func resetZoom() { tab.resetZoom() }

    deinit {
        // NB: Freeing the LBTab would close it too. This only makes the order plain.
        tab.close()
    }

    private func refresh() {
        title = tab.title
        url = tab.url
        siteForDisplay = tab.siteForDisplay ?? ""
        isLoading = tab.isLoading
        canGoBack = tab.canGoBack
        canGoForward = tab.canGoForward
        zoomLevel = tab.zoomLevel
        favicon = tab.favicon
        changeCount += 1
    }
}
