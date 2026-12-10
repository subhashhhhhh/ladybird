/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

// What a command acts on: the window it is for, and how to open the app's own windows, which only a view can.
@MainActor
struct CommandContext {
    let window: WindowModel?
    let openWindow: (String) -> Void
}

// One thing the browser does, by name: the menu bar and the command bar (LAD-55) both list these, so they never
// disagree on a command's name, shortcut, or whether it can be done now.
@MainActor
struct BrowserCommand: Identifiable {
    let id: String
    let title: (WindowModel?) -> String
    // Other words the command bar finds it by, besides its title's.
    var keywords: [String] = []
    var shortcut: KeyboardShortcut?
    var isAvailable: (WindowModel?) -> Bool = { _ in true }
    // Whether the command bar offers it now, on top of isAvailable: for what the menu bar can't follow as it changes.
    var isOfferedInBar: () -> Bool = { true }
    // The command bar leaves out what it would make no sense to run from it, as opening the bar itself.
    var showsInCommandBar = true
    let perform: (CommandContext) -> Void

    init(_ id: String, _ title: String, keywords: [String] = [], shortcut: KeyboardShortcut? = nil,
        isAvailable: @escaping (WindowModel?) -> Bool = { _ in true }, showsInCommandBar: Bool = true,
        perform: @escaping (CommandContext) -> Void) {
        self.init(id, title: { _ in title }, keywords: keywords, shortcut: shortcut, isAvailable: isAvailable,
            showsInCommandBar: showsInCommandBar, perform: perform)
    }

    init(_ id: String, title: @escaping (WindowModel?) -> String, keywords: [String] = [], shortcut: KeyboardShortcut? = nil,
        isAvailable: @escaping (WindowModel?) -> Bool = { _ in true }, showsInCommandBar: Bool = true,
        perform: @escaping (CommandContext) -> Void) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.shortcut = shortcut
        self.isAvailable = isAvailable
        self.showsInCommandBar = showsInCommandBar
        self.perform = perform
    }

    // The shortcut as the menu bar shows it, as "⇧⌘T".
    var shortcutText: String? {
        guard let shortcut else { return nil }
        var text = ""
        if shortcut.modifiers.contains(.control) { text += "⌃" }
        if shortcut.modifiers.contains(.option) { text += "⌥" }
        if shortcut.modifiers.contains(.shift) { text += "⇧" }
        if shortcut.modifiers.contains(.command) { text += "⌘" }
        switch shortcut.key {
        case .delete: text += "⌫"
        case .tab: text += "⇥"
        case .leftArrow: text += "←"
        case .rightArrow: text += "→"
        case .upArrow: text += "↑"
        case .downArrow: text += "↓"
        case .return: text += "↩"
        case .escape: text += "⎋"
        default: text += String(shortcut.key.character).uppercased()
        }
        return text
    }
}

@MainActor
enum BrowserCommands {
    private static func hasTab(_ window: WindowModel?) -> Bool { window?.selectedTab != nil }
    private static func hasOtherTabs(_ window: WindowModel?) -> Bool { (window?.visibleTabs.count ?? 0) > 1 }
    private static func hasSpaces(_ window: WindowModel?) -> Bool { window.map { !$0.isPrivate } ?? false }
    private static func open(_ address: String) { BrowserController.shared.activateOrOpenTab(with: URL(string: address)!) }

    // MARK: File

    static let newTab = BrowserCommand("new-tab", "New Tab", shortcut: KeyboardShortcut("t"),
        isAvailable: { $0 != nil }, showsInCommandBar: false) { $0.window?.composeNewTab() }
    static let newWindow = BrowserCommand("new-window", "New Window", shortcut: KeyboardShortcut("n")) { _ in
        BrowserController.shared.openNewWindow()
    }
    static let newPrivateWindow = BrowserCommand("new-private-window", "New Private Window", keywords: ["incognito"],
        shortcut: KeyboardShortcut("n", modifiers: [.command, .shift])) { _ in
        BrowserController.shared.openNewWindow(isPrivate: true)
    }
    static let openLocation = BrowserCommand("open-location", "Open Location…", shortcut: KeyboardShortcut("l"),
        isAvailable: { $0 != nil }, showsInCommandBar: false) { $0.window?.focusAddressField() }
    static let closeTab = BrowserCommand("close-tab", "Close Tab", shortcut: KeyboardShortcut("w"), isAvailable: { $0 != nil }) { context in
        guard let window = context.window else { return }
        if let tab = window.selectedTab {
            window.closeAskingPage(tab)
        } else {
            window.requestWindowClose()
        }
    }
    static let closeWindow = BrowserCommand("close-window", "Close Window", shortcut: KeyboardShortcut("w", modifiers: [.command, .shift]),
        isAvailable: { $0 != nil }) { $0.window?.requestWindowClose() }
    // NB: Not unavailable in the menu from LBSession.hasClosedUnits, which SwiftUI wouldn't see change; the command bar,
    //     which asks as the user types, leaves it out while nothing is closed.
    static let reopenClosedTab: BrowserCommand = {
        var command = BrowserCommand("reopen-closed-tab", "Reopen Closed Tab", keywords: ["undo close", "restore"],
            shortcut: KeyboardShortcut("t", modifiers: [.command, .shift])) { BrowserController.shared.reopenClosed(from: $0.window) }
        command.isOfferedInBar = { LBSession.hasClosedUnits }
        return command
    }()

    // MARK: View

    static let reload = BrowserCommand("reload", "Reload Page", keywords: ["refresh"], shortcut: KeyboardShortcut("r"),
        isAvailable: hasTab) { $0.window?.selectedTab?.reload() }
    static let reloadWithoutCache = BrowserCommand("reload-without-cache", "Reload Page Without Cache", keywords: ["refresh", "hard reload"],
        shortcut: KeyboardShortcut("r", modifiers: [.command, .shift]), isAvailable: hasTab) { $0.window?.selectedTab?.reloadBypassingCache() }
    static let stopLoading = BrowserCommand("stop-loading", "Stop Loading", shortcut: KeyboardShortcut("."),
        isAvailable: { $0?.selectedTab?.isLoading ?? false }) { $0.window?.selectedTab?.stopLoading() }
    static let back = BrowserCommand("back", "Back", shortcut: KeyboardShortcut("["),
        isAvailable: { $0?.selectedTab?.canGoBack ?? false }) { $0.window?.selectedTab?.goBack() }
    static let forward = BrowserCommand("forward", "Forward", shortcut: KeyboardShortcut("]"),
        isAvailable: { $0?.selectedTab?.canGoForward ?? false }) { $0.window?.selectedTab?.goForward() }
    // NB: ⌘=, as + needs Shift on most keyboards.
    static let zoomIn = BrowserCommand("zoom-in", "Zoom In", keywords: ["bigger", "larger"], shortcut: KeyboardShortcut("="),
        isAvailable: hasTab) { $0.window?.selectedTab?.zoomIn() }
    static let zoomOut = BrowserCommand("zoom-out", "Zoom Out", keywords: ["smaller"], shortcut: KeyboardShortcut("-"),
        isAvailable: hasTab) { $0.window?.selectedTab?.zoomOut() }
    static let actualSize = BrowserCommand("actual-size", "Actual Size", keywords: ["zoom", "reset zoom"], shortcut: KeyboardShortcut("0"),
        isAvailable: hasTab) { $0.window?.selectedTab?.resetZoom() }
    static let viewSource = BrowserCommand("view-source", "View Page Source", keywords: ["html"],
        shortcut: KeyboardShortcut("u", modifiers: [.command, .option]),
        isAvailable: { $0?.selectedTab?.canViewSource ?? false }) { $0.window?.selectedTab?.viewSource() }
    static let compactMode = BrowserCommand("compact-mode", title: { _ in SidebarLayout.shared.isCompact ? "Turn Off Compact Mode" : "Turn On Compact Mode" },
        keywords: ["sidebar", "hide sidebar", "show sidebar"], shortcut: KeyboardShortcut("s")) { _ in SidebarLayout.shared.isCompact.toggle() }
    static let tabsOnRight = BrowserCommand("tabs-on-right", title: { _ in SidebarLayout.shared.isOnRight ? "Put Tabs on the Left" : "Put Tabs on the Right" },
        keywords: ["sidebar"]) { _ in SidebarLayout.shared.isOnRight.toggle() }
    static let screenshot = BrowserCommand("screenshot", "Take Screenshot…", keywords: ["capture"], isAvailable: hasTab) {
        $0.window?.selectedTab?.startScreenshot()
    }
    // NB: For Firefox's developer tools to connect (LAD-45). The bar over the page tells the port while it's on.
    static let devTools = BrowserCommand("devtools", title: { _ in NotificationBarsModel.shared.devToolsPort == nil ? "Enable DevTools" : "Disable DevTools" },
        keywords: ["developer", "inspector"]) { _ in LBHub.toggleDevTools() }

    // MARK: Edit

    static let find = BrowserCommand("find", "Find…", keywords: ["find in page", "search page"], shortcut: KeyboardShortcut("f"),
        isAvailable: hasTab) { $0.window?.selectedTab?.openFindBar() }
    static let findNext = BrowserCommand("find-next", "Find Next", shortcut: KeyboardShortcut("g"),
        isAvailable: hasTab, showsInCommandBar: false) { $0.window?.selectedTab?.findNext() }
    static let findPrevious = BrowserCommand("find-previous", "Find Previous", shortcut: KeyboardShortcut("g", modifiers: [.command, .shift]),
        isAvailable: hasTab, showsInCommandBar: false) { $0.window?.selectedTab?.findPrevious() }

    // MARK: App, History, Bookmarks and Window

    static let settings = BrowserCommand("settings", "Settings…", keywords: ["preferences", "options"], shortcut: KeyboardShortcut(",")) {
        // Spinne's own Settings, in a tab of the window (LAD-72); about:settings has every setting, from its Advanced.
        NativePage.open(.settings, in: $0.window)
    }
    // The tab goes to the start page, as Safari's and upstream's Qt browser's Home (LAD-57).
    static let home = BrowserCommand("home", "Home", keywords: ["start page", "new tab page"],
        shortcut: KeyboardShortcut("h", modifiers: [.command, .shift]), isAvailable: hasTab) { $0.window?.selectedTab?.load(LBHub.newTabPageURL) }
    static let history = BrowserCommand("history", "Show All History", shortcut: KeyboardShortcut("y")) { NativePage.open(.history, in: $0.window) }
    static let clearBrowsingData = BrowserCommand("clear-browsing-data", "Clear Browsing Data…", keywords: ["cookies", "cache", "delete history"],
        shortcut: KeyboardShortcut(.delete, modifiers: [.command, .shift])) { _ in open("about:settings#clearBrowsingData") }
    static let bookmark = BrowserCommand("bookmark", title: { window in
        window.flatMap { w in w.selectedTab?.url.map { BookmarksModel.shared.isBookmarked($0) } } == true ? "Edit Bookmark…" : "Bookmark This Page…"
    }, keywords: ["favorite", "save"], shortcut: KeyboardShortcut("d"), isAvailable: { $0?.selectedTab?.url != nil }) { $0.window?.toggleBookmarkEditor() }
    static let showBookmarks = BrowserCommand("show-bookmarks", "Show All Bookmarks", shortcut: KeyboardShortcut("b", modifiers: [.command, .option])) {
        NativePage.open(.bookmarks, in: $0.window)
    }
    // NB: Not from a private window, which keeps nothing.
    static let importFromBrowser = BrowserCommand("import", "Import from Another Browser…",
        keywords: ["bookmarks", "history", "chrome", "safari", "firefox", "arc", "edge", "brave"],
        isAvailable: { $0.map { !$0.isPrivate } ?? false }) { $0.window?.isShowingImporter = true }
    static let downloads = BrowserCommand("downloads", "Downloads", shortcut: KeyboardShortcut("l", modifiers: [.command, .option])) {
        NativePage.open(.downloads, in: $0.window)
    }
    static let passwords = BrowserCommand("passwords", "Passwords…", keywords: ["passwords", "sign-ins", "logins", "keychain"],
        shortcut: KeyboardShortcut("p", modifiers: [.command, .option])) { $0.openWindow("passwords") }
    static let showWelcome = BrowserCommand("show-welcome", "Welcome to Spinne", keywords: ["welcome", "tour", "introduction", "onboarding"],
        isAvailable: { window in window.map { !$0.isPrivate } ?? false }) { WelcomeModel.shared.replay(in: $0.window) }
    static let taskManager = BrowserCommand("task-manager", "Task Manager", keywords: ["processes", "memory"]) { $0.openWindow("task-manager") }

    // MARK: Tabs

    static let nextTab = BrowserCommand("next-tab", "Show Next Tab", shortcut: KeyboardShortcut(.tab, modifiers: .control),
        isAvailable: hasOtherTabs) {
        $0.window?.selectNextTab(by: 1)
    }
    static let previousTab = BrowserCommand("previous-tab", "Show Previous Tab", shortcut: KeyboardShortcut(.tab, modifiers: [.control, .shift]),
        isAvailable: hasOtherTabs) {
        $0.window?.selectNextTab(by: -1)
    }
    // As Safari's Mute This Tab: the page's sound, whether or not it plays now.
    static let muteTab = BrowserCommand("mute-tab", title: { $0?.selectedTab?.isMuted == true ? "Unmute Tab" : "Mute Tab" },
        keywords: ["sound", "audio", "silence"], isAvailable: hasTab) { $0.window?.selectedTab?.toggleMute() }
    static let duplicateTab = BrowserCommand("duplicate-tab", "Duplicate Tab", keywords: ["copy tab"],
        isAvailable: { $0?.selectedTab?.url != nil }) { context in
        if let window = context.window, let tab = window.selectedTab {
            window.duplicate(tab)
        }
    }
    static let moveTabToNewWindow = BrowserCommand("move-tab-to-new-window", "Move Tab to New Window", isAvailable: hasTab) { context in
        if let tab = context.window?.selectedTab {
            BrowserController.shared.moveToNewWindow(tab)
        }
    }
    static let pinTab = BrowserCommand("pin-tab", title: { $0?.selectedTab?.isPinned == true ? "Unpin Tab" : "Pin Tab" }, isAvailable: hasTab) { context in
        guard let window = context.window, let tab = window.selectedTab else { return }
        if tab.isPinned {
            window.unpin(tab)
        } else {
            window.pin(tab)
        }
    }
    static let clearTabs = BrowserCommand("clear-tabs", "Clear Tabs", keywords: ["close all tabs"],
        isAvailable: { !($0?.listTabs.isEmpty ?? true) }) { $0.window?.closeUnpinnedTabs() }

    // MARK: Spaces (LAD-47). A private window has one only.

    static let nextSpace = BrowserCommand("next-space", "Next Space", shortcut: KeyboardShortcut(.rightArrow, modifiers: [.command, .option]),
        isAvailable: hasSpaces) { $0.window?.switchToAdjacentSpace(by: 1) }
    static let previousSpace = BrowserCommand("previous-space", "Previous Space", shortcut: KeyboardShortcut(.leftArrow, modifiers: [.command, .option]),
        isAvailable: hasSpaces) { $0.window?.switchToAdjacentSpace(by: -1) }
    static let newSpace = BrowserCommand("new-space", "New Space", shortcut: KeyboardShortcut("n", modifiers: [.control, .shift]),
        isAvailable: hasSpaces) { $0.window?.addSpace() }
    static let editSpace = BrowserCommand("edit-space", "Edit Space…", keywords: ["rename space", "theme"], isAvailable: hasSpaces) { context in
        context.window?.editingSpaceID = context.window?.activeSpaceID
    }
    static let deleteSpace = BrowserCommand("delete-space", "Delete Space",
        isAvailable: { hasSpaces($0) && ($0?.spaces.count ?? 0) >= 2 }) { context in
        if let window = context.window {
            window.requestDeleteSpace(window.activeSpaceID)
        }
    }

    // Every command, in the menu bar's order, for the command bar to search.
    static let all: [BrowserCommand] = [
        newTab, newWindow, newPrivateWindow, openLocation, closeTab, closeWindow, reopenClosedTab,
        reload, reloadWithoutCache, stopLoading, back, forward, zoomIn, zoomOut, actualSize, viewSource, compactMode,
        tabsOnRight, screenshot, devTools,
        find, findNext, findPrevious,
        settings, passwords, home, history, clearBrowsingData, bookmark, showBookmarks, importFromBrowser, downloads, taskManager, showWelcome,
        nextTab, previousTab, muteTab, duplicateTab, moveTabToNewWindow, pinTab, clearTabs,
        nextSpace, previousSpace, newSpace, editSpace, deleteSpace,
    ]
}

// A command as a menu item: its title, shortcut, and whether it can be done now, from the command itself.
struct CommandMenuButton: View {
    let command: BrowserCommand
    let context: CommandContext

    init(_ command: BrowserCommand, _ context: CommandContext) {
        self.command = command
        self.context = context
    }

    var body: some View {
        Button(command.title(context.window)) { command.perform(context) }
            .keyboardShortcut(command.shortcut)
            .disabled(!command.isAvailable(context.window))
    }
}
