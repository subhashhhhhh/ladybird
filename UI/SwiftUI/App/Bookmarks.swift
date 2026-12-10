/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

// The browser's bookmarks (LAD-31), as the app shows them, and what about:bookmarks asks of it. Updated on each change.
@MainActor
@Observable
final class BookmarksModel {
    static let shared = BookmarksModel()

    private(set) var rootItems: [LBBookmarkItem] = LBBookmarks.rootItems
    // Counts up on each change, for views that ask the store directly, as whether a page is bookmarked.
    private(set) var revision = 0
    @ObservationIgnored private let pageDelegate = BookmarksPageDelegate()

    private init() {
        LBBookmarks.onChange = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rootItems = LBBookmarks.rootItems
                self.revision += 1
            }
        }
        LBBookmarks.pageDelegate = pageDelegate
    }

    func isBookmarked(_ url: URL?) -> Bool {
        _ = revision
        guard let url else { return false }
        return LBBookmarks.isBookmarked(url)
    }

    // All folders, depth first, with their depth, for the editor's folder picker.
    var folders: [(item: LBBookmarkItem, depth: Int)] {
        var result: [(LBBookmarkItem, Int)] = []
        func walk(_ items: [LBBookmarkItem], _ depth: Int) {
            for item in items where item.isFolder {
                result.append((item, depth))
                walk(item.children, depth + 1)
            }
        }
        walk(rootItems, 0)
        return result
    }
}

// What the bookmark editor sheet edits.
struct BookmarkEditorRequest: Identifiable {
    enum Kind {
        // A new bookmark of the tab's page.
        case addPage(TabModel)
        case addBookmark
        case editBookmark(LBBookmarkItem)
        case addFolder
        case editFolder(LBBookmarkItem)
    }

    let id = UUID()
    let kind: Kind
    var folderID: String?
}

// Adding or editing a bookmark or a folder: its name, its URL (for a bookmark), and the folder it's in.
struct BookmarkEditor: View {
    let request: BookmarkEditorRequest
    let dismiss: () -> Void
    @State private var title = ""
    @State private var url = ""
    @State private var folderID: String?
    @FocusState private var nameIsFocused: Bool
    private let bookmarks = BookmarksModel.shared

    private var isFolder: Bool {
        switch request.kind {
        case .addFolder, .editFolder: true
        default: false
        }
    }

    private var heading: String {
        switch request.kind {
        case .addPage, .addBookmark: "Add Bookmark"
        case .editBookmark: "Edit Bookmark"
        case .addFolder: "New Folder"
        case .editFolder: "Edit Folder"
        }
    }

    private var editedID: String? {
        switch request.kind {
        case .editBookmark(let item), .editFolder(let item): item.identifier
        default: nil
        }
    }

    private var parsedURL: URL? {
        let text = url.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, let url = URL(string: text), url.scheme != nil else { return nil }
        return url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // NB: The sheet's identifier is on its heading: one on the sheet's stack replaced each field's.
            Text(heading)
                .font(.headline)
                .accessibilityIdentifier("bookmark-editor")
            Form {
                TextField("Name", text: $title)
                    .focused($nameIsFocused)
                    .accessibilityIdentifier("bookmark-name-field")
                if !isFolder {
                    TextField("URL", text: $url)
                        .accessibilityIdentifier("bookmark-url-field")
                        .disabled(isPageBookmark)
                }
                Picker("Folder", selection: $folderID) {
                    Text("Bookmarks").tag(String?.none)
                    // NB: A folder can't go in itself or a folder in it.
                    ForEach(bookmarks.folders.filter { !isInEditedFolder($0.item) }, id: \.item.identifier) { folder in
                        Text(String(repeating: "    ", count: folder.depth + 1) + folder.item.displayTitle)
                            .tag(Optional(folder.item.identifier))
                    }
                }
                .accessibilityIdentifier("bookmark-folder-picker")
            }
            HStack {
                if case .editBookmark(let item) = request.kind {
                    Button("Remove") {
                        LBBookmarks.removeItem(item.identifier)
                        dismiss()
                    }
                    .accessibilityIdentifier("bookmark-remove-button")
                }
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("bookmark-cancel-button")
                Button("Done", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isFolder && !isPageBookmark && parsedURL == nil)
                    .accessibilityIdentifier("bookmark-done-button")
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            load()
            // NB: The page view keeps the keyboard until it gives it up.
            DispatchQueue.main.async {
                if let window = NSApp.keyWindow, window.firstResponder is LBPageView {
                    window.makeFirstResponder(nil)
                }
                nameIsFocused = true
            }
        }
    }

    private var isPageBookmark: Bool {
        if case .addPage = request.kind { return true }
        return false
    }

    private func isInEditedFolder(_ folder: LBBookmarkItem) -> Bool {
        guard case .editFolder(let edited) = request.kind else { return false }
        if folder.identifier == edited.identifier { return true }
        var parent = LBBookmarks.parentFolderID(ofItem: folder.identifier)
        while let id = parent {
            if id == edited.identifier { return true }
            parent = LBBookmarks.parentFolderID(ofItem: id)
        }
        return false
    }

    private func load() {
        folderID = request.folderID
        switch request.kind {
        case .addPage(let tab):
            title = tab.title
            url = tab.url?.absoluteString ?? ""
        case .addBookmark, .addFolder:
            break
        case .editBookmark(let item), .editFolder(let item):
            title = item.title ?? ""
            url = item.url?.absoluteString ?? ""
            folderID = LBBookmarks.parentFolderID(ofItem: item.identifier)
        }
    }

    private func save() {
        let name = title.trimmingCharacters(in: .whitespaces)
        switch request.kind {
        case .addPage(let tab):
            if let bridgeTab = tab.bridgeTab {
                LBBookmarks.addBookmark(for: bridgeTab, title: name, inFolder: folderID)
            }
        case .addBookmark:
            if let parsedURL {
                LBBookmarks.addBookmark(with: parsedURL, title: name, inFolder: folderID)
            }
        case .editBookmark(let item):
            if let parsedURL {
                LBBookmarks.editBookmark(item.identifier, url: parsedURL, title: name)
            }
        case .addFolder:
            LBBookmarks.addFolder(withTitle: name, inFolder: folderID)
        case .editFolder(let item):
            LBBookmarks.editFolder(item.identifier, title: name)
        }
        // A changed folder moves the item to the end of the new one.
        if let id = editedID, LBBookmarks.parentFolderID(ofItem: id) != folderID {
            let count = folderID.flatMap { LBBookmarks.item(withID: $0)?.children.count } ?? LBBookmarks.rootItems.count
            LBBookmarks.moveItem(id, toFolder: folderID, at: count)
        }
        dismiss()
    }
}

extension BrowserController {
    // The window the user used last.
    var frontWindow: WindowModel? { allWindows.first { $0.nsWindow?.isKeyWindow == true } ?? allWindows.last }

    func openWindow(with url: URL, isPrivate: Bool) {
        guard let tab = TabModel(isPrivate: isPrivate) else { return }
        tab.load(url)
        openWindow(with: [tab], isPrivate: isPrivate)
    }
}

// The menus of bookmarks: in the Bookmarks menu, the sidebar's bookmarks button, and for an item in about:bookmarks.
@MainActor
enum BookmarkMenus {
    // A bookmark opens in the front window's tab; ⌘-click in a new tab.
    static func open(_ url: URL, inNewTab: Bool = false) {
        guard let window = BrowserController.shared.frontWindow else {
            BrowserController.shared.activateOrOpenTab(with: url)
            return
        }
        if inNewTab || window.selectedTab == nil {
            window.openNewTab(url: url)
        } else {
            window.selectedTab?.load(url)
        }
    }

    static func openAll(in folder: LBBookmarkItem) {
        guard let window = BrowserController.shared.frontWindow else { return }
        for child in folder.children where !child.isFolder {
            if let url = child.url {
                window.openNewTab(url: url, activate: false)
            }
        }
    }

    // The menu for an item, or for a folder's empty space, as the Qt frontend's bookmarks bar has it.
    static func contextMenu(for item: LBBookmarkItem?, folderID: String?, parentFolderID: String?) -> NSMenu {
        let menu = NSMenu()
        let window = BrowserController.shared.frontWindow
        func add(_ title: String, _ action: @escaping () -> Void) {
            menu.addItem(BlockMenuItem(title: title, action: action))
        }
        guard let item else {
            add("Add Bookmark…") { window?.bookmarkEditor = BookmarkEditorRequest(kind: .addBookmark, folderID: folderID) }
            add("New Folder…") { window?.bookmarkEditor = BookmarkEditorRequest(kind: .addFolder, folderID: folderID) }
            return menu
        }
        if item.isFolder {
            add("Open All in Tabs") { openAll(in: item) }
            menu.addItem(.separator())
            add("Edit Folder…") { window?.bookmarkEditor = BookmarkEditorRequest(kind: .editFolder(item)) }
            add("Delete Folder") { LBBookmarks.removeItem(item.identifier) }
            menu.addItem(.separator())
            add("Add Bookmark…") { window?.bookmarkEditor = BookmarkEditorRequest(kind: .addBookmark, folderID: item.identifier) }
            add("New Folder…") { window?.bookmarkEditor = BookmarkEditorRequest(kind: .addFolder, folderID: item.identifier) }
            return menu
        }
        if let url = item.url {
            add("Open") { open(url) }
            add("Open in New Tab") { open(url, inNewTab: true) }
            add("Open in New Window") { BrowserController.shared.openWindow(with: url, isPrivate: false) }
            add("Open in Private Window") { BrowserController.shared.openWindow(with: url, isPrivate: true) }
            menu.addItem(.separator())
            add("Edit…") { window?.bookmarkEditor = BookmarkEditorRequest(kind: .editBookmark(item)) }
            add("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
            menu.addItem(.separator())
            add("Delete") { LBBookmarks.removeItem(item.identifier) }
            menu.addItem(.separator())
            add("New Folder…") { window?.bookmarkEditor = BookmarkEditorRequest(kind: .addFolder, folderID: parentFolderID) }
        }
        return menu
    }

    // The items of a folder (or the top level), with folders as submenus.
    static func appendItems(_ items: [LBBookmarkItem], to menu: NSMenu) {
        if items.isEmpty {
            let empty = NSMenuItem(title: "(Empty)", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return
        }
        for item in items {
            if item.isFolder {
                let submenu = NSMenu(title: item.displayTitle)
                appendItems(item.children, to: submenu)
                let bookmarkCount = item.children.filter { !$0.isFolder }.count
                if bookmarkCount > 0 {
                    submenu.addItem(.separator())
                    submenu.addItem(BlockMenuItem(title: "Open All in Tabs (\(bookmarkCount))") { openAll(in: item) })
                }
                let folderItem = NSMenuItem(title: item.displayTitle, action: nil, keyEquivalent: "")
                folderItem.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
                folderItem.submenu = submenu
                menu.addItem(folderItem)
            } else if let url = item.url {
                let bookmarkItem = BlockMenuItem(title: item.displayTitle) {
                    open(url, inNewTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
                }
                bookmarkItem.image = item.favicon.map { favicon in
                    favicon.size = NSSize(width: 16, height: 16)
                    return favicon
                } ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
                bookmarkItem.toolTip = url.absoluteString
                menu.addItem(bookmarkItem)
            }
        }
    }
}

// A menu item that runs a closure.
final class BlockMenuItem: NSMenuItem {
    private let block: () -> Void

    init(title: String, action block: @escaping () -> Void) {
        self.block = block
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc private func run() {
        block()
    }
}

// What about:bookmarks asks of the app: a menu at the pointer, or a new folder.
private final class BookmarksPageDelegate: NSObject, LBBookmarksPageDelegate {
    func bookmarksPageShowMenu(for item: LBBookmarkItem?, folderID: String?, parentFolderID: String?) {
        MainActor.assumeIsolated {
            let menu = BookmarkMenus.contextMenu(for: item, folderID: folderID, parentFolderID: parentFolderID)
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }
    }

    func bookmarksPageNewFolder(in folderID: String?) {
        MainActor.assumeIsolated {
            BrowserController.shared.frontWindow?.bookmarkEditor = BookmarkEditorRequest(kind: .addFolder, folderID: folderID)
        }
    }
}

// In the sidebar's Spaces row: the bookmarks, as a menu, in place of a bookmarks bar.
struct BookmarksButton: View {
    let window: WindowModel
    private let bookmarks = BookmarksModel.shared

    var body: some View {
        Button {
            let menu = NSMenu()
            BookmarkMenus.appendItems(bookmarks.rootItems, to: menu)
            menu.addItem(.separator())
            menu.addItem(BlockMenuItem(title: "Show All Bookmarks") {
                AppWindows.open("bookmarks")
            })
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        } label: {
            Image(systemName: "book")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.white.opacity(0.7))
        .help("Bookmarks")
        .accessibilityLabel("Bookmarks")
        .accessibilityIdentifier("bookmarks-button")
    }
}

// In the address field: whether the page is bookmarked; a click (or ⌘D) adds it, or edits its bookmark.
struct BookmarkStar: View {
    let window: WindowModel
    let tab: TabModel?
    private let bookmarks = BookmarksModel.shared

    var body: some View {
        let isBookmarked = bookmarks.isBookmarked(tab?.url)
        Button {
            window.toggleBookmarkEditor()
        } label: {
            Image(systemName: isBookmarked ? "star.fill" : "star")
                .font(.system(size: 11))
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.white.opacity(isBookmarked ? 0.95 : 0.6))
        .help(isBookmarked ? "Edit Bookmark" : "Bookmark This Page")
        .accessibilityLabel(isBookmarked ? "Edit Bookmark" : "Bookmark This Page")
        .accessibilityValue(isBookmarked ? "bookmarked" : "")
        .accessibilityIdentifier("bookmark-star")
        .disabled(tab?.url == nil)
    }
}

// The bookmarks in the Bookmarks menu: folders as submenus.
struct BookmarkMenuItems: View {
    let items: [LBBookmarkItem]

    var body: some View {
        ForEach(items, id: \.identifier) { item in
            if item.isFolder {
                Menu(item.displayTitle) {
                    if item.children.isEmpty {
                        Text("(Empty)")
                    } else {
                        BookmarkMenuItems(items: item.children)
                        Divider()
                        Button("Open All in Tabs") { BookmarkMenus.openAll(in: item) }
                    }
                }
            } else if let url = item.url {
                Button(item.displayTitle) { BookmarkMenus.open(url) }
            }
        }
    }
}
