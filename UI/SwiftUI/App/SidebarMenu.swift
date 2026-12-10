/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import SwiftUI
import LadybirdBridge

// What the sidebar's menus do (LAD-52), beyond what other menus do already.
extension WindowModel {
    // A new tab at the same address, after the tab, in its folder, in front.
    func duplicate(_ tab: TabModel) {
        guard let url = tab.url, let copy = TabModel(isPrivate: isPrivate, container: tab.containerID) else { return }
        copy.matchViewport(of: tab)
        copy.load(url)
        copy.folderID = tab.isPinned ? nil : tab.folderID
        insert(copy, after: tab, activate: true)
    }

    // Closes the other tabs of the tab's Space's list. Tiles stay, and so do tabs in folders, as with Clear.
    func closeOtherTabs(than tab: TabModel) {
        for other in listTabs where other.id != tab.id && other.folderID == nil {
            close(other)
        }
        if !tab.isPinned {
            select(tab)
        }
    }

    func copyLink(of tab: TabModel) {
        guard let url = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    // Reloads the tiles and the tabs of the active Space's list.
    func reloadAllTabs() {
        for tab in visibleTabs {
            tab.reload()
        }
    }

    // A bookmarks folder named after the Space, with a bookmark for each tab of its list.
    func bookmarkAllTabs() {
        let tabs = listTabs.filter { $0.url != nil }
        guard !tabs.isEmpty else { return }
        let folderID = LBBookmarks.addFolder(withTitle: isPrivate ? "Tabs" : activeSpace.name, inFolder: nil)
        for tab in tabs {
            if let bridgeTab = tab.bridgeTab {
                LBBookmarks.addBookmark(for: bridgeTab, title: nil, inFolder: folderID)
            } else if let url = tab.url {
                LBBookmarks.addBookmark(with: url, title: tab.displayTitle, inFolder: folderID)
            }
        }
    }
}

// The menu of the sidebar's empty space and its top row (LAD-52).
struct SidebarMenu: View {
    let window: WindowModel

    var body: some View {
        Button("New Tab") { window.composeNewTab() }
        Button("New Folder") { window.newFolder() }
        Divider()
        Button("Reload All Tabs") { window.reloadAllTabs() }
            .disabled(window.visibleTabs.isEmpty)
        Button("Bookmark All Tabs") { window.bookmarkAllTabs() }
            .disabled(window.listTabs.isEmpty)
        Button("Reopen Closed Tab") { BrowserController.shared.reopenClosed(from: window) }
        Divider()
        Button("Edit Theme…") { window.startEditingTheme() }
            .disabled(window.isPrivate)
        Toggle("Compact Mode", isOn: Binding(get: { SidebarLayout.shared.isCompact }, set: { SidebarLayout.shared.isCompact = $0 }))
        Toggle("Tabs on the Right", isOn: Binding(get: { SidebarLayout.shared.isOnRight }, set: { SidebarLayout.shared.isOnRight = $0 }))
    }
}

// The ··· at the end of the Space's header (LAD-66): Clear, the bookmarks, and the Space's own items, in one menu.
struct SpaceMenuButton: View {
    let window: WindowModel

    var body: some View {
        Button(action: showMenu) {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.white.opacity(0.7))
        .help("Clear, bookmarks and the Space")
        .accessibilityLabel("More")
        .accessibilityIdentifier("space-menu-button")
        // NB: What the menu offers is also an action of the button, for assistive apps, which don't see the menu.
        .accessibilityAction(named: "Clear") { window.closeUnpinnedTabs() }
        .accessibilityAction(named: "Show All Bookmarks") { BookmarkMenus.open(URL(string: "about:bookmarks")!, inNewTab: true) }
    }

    private func showMenu() {
        let menu = NSMenu()
        let clear = BlockMenuItem(title: "Clear Unpinned Tabs") { window.closeUnpinnedTabs() }
        clear.isEnabled = !window.listTabs.isEmpty
        menu.autoenablesItems = false
        menu.addItem(clear)
        menu.addItem(.separator())
        let bookmarks = NSMenuItem(title: "Bookmarks", action: nil, keyEquivalent: "")
        let bookmarksMenu = NSMenu(title: "Bookmarks")
        BookmarkMenus.appendItems(BookmarksModel.shared.rootItems, to: bookmarksMenu)
        bookmarksMenu.addItem(.separator())
        bookmarksMenu.addItem(BlockMenuItem(title: "Show All Bookmarks") {
            BookmarkMenus.open(URL(string: "about:bookmarks")!, inNewTab: true)
        })
        bookmarks.submenu = bookmarksMenu
        menu.addItem(bookmarks)
        if !window.isPrivate {
            menu.addItem(.separator())
            menu.addItem(BlockMenuItem(title: "Edit Space…") { window.editingSpaceID = window.activeSpaceID })
            menu.addItem(BlockMenuItem(title: "Edit Theme…") { window.startEditingTheme() })
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}
