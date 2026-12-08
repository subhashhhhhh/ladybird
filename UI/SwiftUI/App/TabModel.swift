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
final class TabModel {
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
    private let tab: LBTab
    // For the page view, which shows this tab's page.
    var bridgeTab: LBTab? { tab.isClosed ? nil : tab }

    // Nil if the Hub isn't connected.
    init?() {
        guard let tab = LBTab.open() else { return nil }
        self.tab = tab
        self.viewID = tab.viewID
        refresh()
        tab.onChange = { [weak self] in
            // NB: LBTab calls this on the main thread, from the engine's event loop inside the main run loop.
            MainActor.assumeIsolated { self?.refresh() }
        }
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
