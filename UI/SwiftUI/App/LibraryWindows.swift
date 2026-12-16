/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// Spinne's Bookmarks and History (LAD-71), windows of their own in the design of the mockups and of Settings: a lilac
// list on the left, and on the right a large title, a search, and the entries in a white card. about:bookmarks and
// about:history stay as upstream's.

// Opens one of the app's own windows from code with no SwiftUI environment of its own, as an AppKit menu's item.
@MainActor
enum AppWindows {
    static var opener: OpenWindowAction?

    // NB: Settings, Bookmarks, History and Downloads are pages of the browser window; the rest are windows.
    @MainActor
    static func open(_ id: String) {
        if let page = NativePage(rawValue: id) {
            NativePage.open(page)
        } else {
            opener?(id: id)
        }
    }
}

// Spinne's own pages: Settings, Bookmarks, History and Downloads open in a tab of the browser window, as Zen's do,
// not in windows of their own. The tab is at the engine's about: address of the same name, so it has a name and an
// icon, is found again rather than opened twice, and comes back with the session; the page's place shows Spinne's
// view instead of the engine's page.
enum NativePage: String, CaseIterable {
    case settings, bookmarks, history, downloads

    var url: URL { URL(string: "about:\(rawValue)")! }

    // NB: Not an address with a fragment, as about:settings#clearBrowsingData: that is one of the engine page's own
    //     dialogs.
    init?(url: URL?) {
        guard let url, url.scheme == "about", url.fragment == nil, url.query == nil else { return nil }
        self.init(rawValue: String(url.absoluteString.dropFirst("about:".count)))
    }

    // Shows the page in the window, or in the one used last: its tab if it has one, a new tab if not.
    // NB: Nothing here brings a window or the app forward: the window asked from is already where the user is.
    @MainActor
    static func open(_ page: NativePage, in window: WindowModel? = nil) {
        guard let window = window ?? BrowserController.shared.frontWindow else {
            BrowserController.shared.activateOrOpenTab(with: page.url)
            return
        }
        if let tab = window.tabs.first(where: { $0.nativePage == page }) {
            window.select(tab)
        } else {
            _ = window.openNewTab(url: page.url)
        }
    }
}

// One of Spinne's own pages, in the page's place.
// The room one of Spinne's own pages has, which decides how it is laid out (see NativePageMetrics).
private struct NativePageSizeKey: EnvironmentKey {
    static let defaultValue = CGSize(width: 740, height: 620)
}

extension EnvironmentValues {
    var nativePageSize: CGSize {
        get { self[NativePageSizeKey.self] }
        set { self[NativePageSizeKey.self] = newValue }
    }
}

// How one of Spinne's own pages sits in the page it's given. A browser window is mostly as large as the screen, so the
// page is laid out for that first: its side column and its content keep to widths that read well, and stand together
// in the middle with more room above, as Zen's and Firefox's settings do, rather than as a narrow column in the top
// left corner of an empty page. In a small window they fill it.
enum NativePageMetrics {
    static let contentWidth: CGFloat = 860

    static func sideWidth(_ size: CGSize) -> CGFloat {
        size.width < 900 ? 210 : 236
    }

    // The room left of the side column and the content together.
    static func margin(_ size: CGSize, hasSide: Bool) -> CGFloat {
        max(0, ((size.width - contentWidth - (hasSide ? sideWidth(size) : 0)) / 2).rounded(.down))
    }

    // The room above the page's title.
    static func top(_ size: CGSize) -> CGFloat {
        size.height >= 820 ? 64 : 36
    }
}

struct NativePageView: View {
    let page: NativePage
    let window: WindowModel

    var body: some View {
        GeometryReader { geometry in
            Group {
                switch page {
                case .settings: SettingsWindowView()
                case .bookmarks: BookmarksWindowView()
                case .history: HistoryWindowView()
                case .downloads: DownloadsPageView(window: window)
                }
            }
            .environment(\.nativePageSize, geometry.size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Spinne.paper2)
        // NB: The engine's page under this one would otherwise go on taking what is typed.
        .onAppear {
            DispatchQueue.main.async {
                if let nsWindow = window.nsWindow, !(nsWindow.firstResponder is NSTextView) {
                    nsWindow.makeFirstResponder(nil)
                }
            }
        }
    }
}

// For checks by eye of a copy nobody drives: -SpinneShow settings:appearance,bookmarks,history,command-bar,theme,new-space,
// edit-space at launch opens each of those a moment after the first window shows, as the user's own command would.
@MainActor
enum LaunchPreview {
    private static var didShow = false

    static func showOnce(in window: WindowModel) {
        guard !didShow else { return }
        didShow = true
        // -SpinneWindowSize 1920x1080: the first window at that size from its screen's top left corner, without coming
        // forward, since most browser windows are as large as the screen and a check in a small one misses what they show.
        if let size = UserDefaults.standard.string(forKey: "SpinneWindowSize")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            // NB: More than once, since the window may not be there yet as its view appears, and SwiftUI may still
            //     give it the frame it kept from the last run.
            for delay in [0, 0.2, 0.6] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak window] in
                    guard let nsWindow = window?.nsWindow, let screen = nsWindow.screen ?? NSScreen.main else { return }
                    let frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - size[1], width: size[0], height: size[1])
                    if nsWindow.frame.size != frame.size || nsWindow.frame.origin.x != frame.origin.x {
                        nsWindow.setFrame(frame, display: true)
                    }
                }
            }
        }
        // -SpinneSwitch dark,light,auto: each choice of appearance in turn, as the picker's buttons make it, the first six
        // seconds after the first window shows and then four seconds apart.
        if let choices = UserDefaults.standard.string(forKey: "SpinneSwitch") {
            for (index, name) in choices.split(separator: ",").enumerated() {
                guard let choice = AppearanceChoice(rawValue: String(name)) else { continue }
                DispatchQueue.main.asyncAfter(deadline: .now() + 6 + 4 * Double(index)) { choice.apply() }
            }
        }
        guard let names = UserDefaults.standard.string(forKey: "SpinneShow") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            for name in names.split(separator: ",").map(String.init) {
                switch name {
                case "bookmarks", "history", "settings", "downloads":
                    if let page = NativePage(rawValue: name) { NativePage.open(page, in: window) }
                case "command-bar":
                    window.composeNewTab()
                case "theme":
                    window.startEditingTheme()
                case "new-space":
                    window.addSpace()
                case "edit-space":
                    window.editingSpaceID = window.activeSpaceID
                default:
                    if name.hasPrefix("settings:"), let pane = SettingsPane(rawValue: String(name.dropFirst("settings:".count))) {
                        SettingsWindowModel.shared.pane = pane
                        NativePage.open(.settings, in: window)
                    }
                }
            }
        }
    }
}

// A page opened from Bookmarks or History: in a new tab of the window they are in.
@MainActor
private func openInBrowser(_ url: URL, inNewTab: Bool = true) {
    if let window = BrowserController.shared.frontWindow {
        _ = window.openNewTab(url: url)
    } else {
        BrowserController.shared.activateOrOpenTab(with: url)
    }
}

// The list on the left, as Settings' is.
private struct LibrarySidebar<Content: View>: View {
    @Environment(\.nativePageSize) private var pageSize
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            content
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.top, NativePageMetrics.top(pageSize) + 4)
        .frame(width: NativePageMetrics.sideWidth(pageSize))
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private struct LibraryListRow: View {
    let symbol: String
    let title: String
    var count: Int?
    var depth = 0
    var dot: Color?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let dot {
                    Circle().fill(dot).frame(width: 10, height: 10).frame(width: 16)
                } else {
                    Image(systemName: symbol).font(.system(size: 12)).frame(width: 16)
                }
                Text(title).font(.system(size: 14, weight: isSelected ? .semibold : .regular)).lineLimit(1)
                Spacer()
                if let count {
                    Text("\(count)").font(.system(size: 12)).monospacedDigit().opacity(0.75)
                }
            }
            .foregroundStyle(isSelected ? SpinneColor.white : Spinne.ink)
            .padding(.leading, 10 + CGFloat(depth) * 16)
            .padding(.trailing, 10)
            .frame(height: 34)
            .background(isSelected ? Spinne.brand : SpinneColor.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct LibrarySearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Spinne.ink3)
            TextField(prompt, text: $text).textFieldStyle(.plain)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Spinne.rule))
    }
}

private struct LibraryCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Spinne.rule))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct HeaderButton: View {
    let symbol: String
    let title: String
    var isDestructive = false
    let action: () -> Void

    @Environment(\.headerButtonsAreIcons) private var isIconOnly

    var body: some View {
        Button(action: action) {
            label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isDestructive ? Spinne.danger : Spinne.ink)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, isIconOnly ? 0 : 12)
                .frame(width: isIconOnly ? 32 : nil, height: 32)
                .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Spinne.rule))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isIconOnly ? title : "")
    }

    // NB: The icon alone keeps the title as its name for assistive apps.
    @ViewBuilder private var label: some View {
        if isIconOnly {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
        } else {
            Label(title, systemImage: symbol)
        }
    }
}

// The head of one of Spinne's pages: its title and the line under it, and its buttons at the other end. The title is
// never broken or cut; where the page is too narrow for the buttons' names beside it, they are their icons alone.
struct PageHeader<Subtitle: View, Buttons: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let subtitle: () -> Subtitle
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 28, weight: .bold)).tracking(-0.4).lineLimit(1).fixedSize().accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("page-title")
                subtitle().lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons() }
                HStack(spacing: 8) { buttons() }.environment(\.headerButtonsAreIcons, true)
            }
        }
    }
}

private struct HeaderButtonsAreIconsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var headerButtonsAreIcons: Bool {
        get { self[HeaderButtonsAreIconsKey.self] }
        set { self[HeaderButtonsAreIconsKey.self] = newValue }
    }
}

// MARK: - Bookmarks

struct BookmarksWindowView: View {
    @Environment(\.nativePageSize) private var pageSize
    private let bookmarks = BookmarksModel.shared
    // The folder shown, or nil for every bookmark.
    @State private var folderID: String?
    @State private var search = ""
    @State private var selectedID: String?

    private struct Row: Identifiable {
        let item: LBBookmarkItem
        let folder: String
        var id: String { item.identifier }
    }

    // Every bookmark under the items, with the folder each is in.
    private static func flatten(_ items: [LBBookmarkItem], folder: String, into rows: inout [Row]) {
        for item in items {
            if item.isFolder {
                flatten(item.children, folder: item.displayTitle, into: &rows)
            } else {
                rows.append(Row(item: item, folder: folder))
            }
        }
    }

    private static func count(_ items: [LBBookmarkItem]) -> Int {
        items.reduce(0) { $0 + ($1.isFolder ? count($1.children) : 1) }
    }

    private var shownFolder: LBBookmarkItem? { folderID.flatMap { LBBookmarks.item(withID: $0) } }

    private var rows: [Row] {
        var rows: [Row] = []
        if let folder = shownFolder {
            Self.flatten(folder.children, folder: folder.displayTitle, into: &rows)
        } else {
            Self.flatten(bookmarks.rootItems, folder: "Bookmarks", into: &rows)
        }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return rows }
        return rows.filter { "\($0.item.displayTitle) \($0.item.url?.absoluteString ?? "")".lowercased().contains(query) }
    }

    var body: some View {
        let all = Self.count(bookmarks.rootItems)
        HStack(spacing: 0) {
            // NB: No side column while there are no folders to choose between: the window's own sidebar is beside it.
            if !bookmarks.folders.isEmpty {
            LibrarySidebar {
                LibraryListRow(symbol: "bookmark.fill", title: "All Bookmarks", count: all, isSelected: folderID == nil) { folderID = nil }
                    .accessibilityIdentifier("bookmarks-all")
                Text("Folders")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Spinne.ink3)
                    .padding(.leading, 10)
                    .padding(.top, 14)
                    .padding(.bottom, 4)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(bookmarks.folders, id: \.item.identifier) { folder in
                            LibraryListRow(symbol: "folder.fill", title: folder.item.displayTitle, count: Self.count(folder.item.children),
                                depth: folder.depth, isSelected: folderID == folder.item.identifier) { folderID = folder.item.identifier }
                                .accessibilityIdentifier("bookmarks-folder")
                        }
                    }
                }
            }
            }
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(title: "Bookmarks") {
                    Text("\(shownFolder?.displayTitle ?? "All") · \(rows.count) bookmark\(rows.count == 1 ? "" : "s")")
                        .font(.system(size: 13)).foregroundStyle(Spinne.ink2)
                        // NB: A bookmark by its address, into the folder shown: the card of the right-click menu's
                        //     "Add Bookmark…", which a menu doesn't offer to assistive technology. The page has no button
                        //     for it, and the line that names the folder is where the action is found.
                        .accessibilityAction(named: "Add Bookmark") {
                            BrowserController.shared.frontWindow?.bookmarkEditor = BookmarkEditorRequest(kind: .addBookmark, folderID: folderID)
                        }
                        .accessibilityIdentifier("bookmarks-subtitle")
                } buttons: {
                    HeaderButton(symbol: "folder.badge.plus", title: "New Folder") {
                        folderID = LBBookmarks.addFolder(withTitle: "New Folder", inFolder: folderID)
                    }
                    .accessibilityIdentifier("bookmarks-new-folder")
                    HeaderButton(symbol: "square.and.arrow.down", title: "Import…") {
                        guard let window = BrowserController.shared.frontWindow else { return }
                        window.isShowingImporter = true
                    }
                    .accessibilityIdentifier("bookmarks-import")
                }
                LibrarySearchField(prompt: "Search", text: $search).accessibilityIdentifier("bookmarks-search")
                HStack(spacing: 0) {
                    // NB: Over the names, which start after their icons.
                    Text("Name").padding(.leading, 26).frame(maxWidth: .infinity, alignment: .leading)
                    Text("Address").frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("bookmarks-column-address")
                    Text("Folder").frame(width: 130, alignment: .leading).accessibilityIdentifier("bookmarks-column-folder")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Spinne.ink3)
                .padding(.horizontal, 16)
                ScrollView {
                    if rows.isEmpty {
                        Text(search.isEmpty ? "No bookmarks here yet. ⌘D bookmarks the page you're on." : "No bookmarks match.")
                            .font(.system(size: 13)).foregroundStyle(Spinne.ink2).frame(maxWidth: .infinity).padding(.top, 40)
                    } else {
                        LibraryCard {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                if index > 0 { Rectangle().fill(Spinne.rule).frame(height: 1) }
                                bookmarkRow(row)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, NativePageMetrics.top(pageSize))
            .padding(.bottom, 24)
            .frame(maxWidth: NativePageMetrics.contentWidth, maxHeight: .infinity, alignment: .topLeading)
        }
        // NB: Together in the middle of a wide page.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Spinne.ink)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bookmarks-window")
    }

    private func bookmarkRow(_ row: Row) -> some View {
        let isSelected = selectedID == row.id
        return HStack(spacing: 0) {
            HStack(spacing: 10) {
                Group {
                    if let favicon = row.item.favicon {
                        Image(nsImage: favicon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "globe").foregroundStyle(Spinne.ink3)
                    }
                }
                .frame(width: 16, height: 16)
                Text(row.item.displayTitle).font(.system(size: 14)).lineLimit(1)
            }
            .padding(.trailing, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.item.url.map { $0.absoluteString.replacingOccurrences(of: "https://", with: "") } ?? "")
                .font(.system(size: 13)).foregroundStyle(Spinne.ink2).lineLimit(1).truncationMode(.middle)
                // NB: A gap before the folder's name, which a long address in a narrow window ran into.
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.folder).font(.system(size: 13)).foregroundStyle(Spinne.ink2).lineLimit(1).frame(width: 130, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(isSelected ? Spinne.tint : SpinneColor.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if let url = row.item.url { openInBrowser(url) } }
        .onTapGesture { selectedID = row.id }
        .contextMenu {
            if let url = row.item.url {
                Button("Open in New Tab") { openInBrowser(url) }
                Button("Copy Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
            Divider()
            Button("Delete") { LBBookmarks.removeItem(row.id) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.item.displayTitle)
        .accessibilityValue(row.item.url?.absoluteString ?? "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { if let url = row.item.url { openInBrowser(url) } }
        .accessibilityAction(named: "Delete") { LBBookmarks.removeItem(row.id) }
        .accessibilityIdentifier("bookmarks-row")
    }
}

// MARK: - History

struct HistoryWindowView: View {
    @Environment(\.nativePageSize) private var pageSize
    @State private var search = ""
    @State private var entries: [LBHistorySite] = []
    @State private var limit = 300

    // The days, the newest first, each with its visits.
    private var days: [(Date, [LBHistorySite])] {
        let calendar = Calendar.current
        var groups: [(Date, [LBHistorySite])] = []
        for entry in entries {
            let day = calendar.startOfDay(for: entry.lastVisited)
            if let last = groups.last, last.0 == day {
                groups[groups.count - 1].1.append(entry)
            } else {
                groups.append((day, [entry]))
            }
        }
        return groups
    }

    private func reload() {
        entries = LBCommandBarData.history(matching: search.trimmingCharacters(in: .whitespaces), offset: 0, limit: limit)
    }

    private static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        let long = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        if calendar.isDateInToday(day) { return "Today — \(long)" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return long
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                PageHeader(title: "History") {
                    Text(entries.isEmpty ? "Nothing yet" : "\(entries.count)\(entries.count == limit ? "+" : "") \(entries.count == 1 ? "page" : "pages")")
                        .font(.system(size: 13)).foregroundStyle(Spinne.ink2)
                } buttons: {
                    HeaderButton(symbol: "trash", title: "Clear Browsing Data…", isDestructive: true) {
                        openInBrowser(URL(string: "about:settings#clearBrowsingData")!)
                    }
                    .accessibilityIdentifier("history-clear")
                }
                LibrarySearchField(prompt: "Search", text: $search).accessibilityIdentifier("history-search")
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if entries.isEmpty {
                            Text(search.isEmpty ? "Pages you visit show here." : "No pages match.")
                                .font(.system(size: 13)).foregroundStyle(Spinne.ink2).frame(maxWidth: .infinity).padding(.top, 40)
                        }
                        ForEach(days, id: \.0) { day, visits in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(Self.dayTitle(day)).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                                LibraryCard {
                                    ForEach(Array(visits.enumerated()), id: \.offset) { index, visit in
                                        if index > 0 { Rectangle().fill(Spinne.rule).frame(height: 1) }
                                        historyRow(visit)
                                    }
                                }
                            }
                        }
                        if entries.count == limit {
                            HeaderButton(symbol: "ellipsis", title: "Show More") { limit += 300; reload() }
                                .frame(maxWidth: .infinity)
                                .accessibilityIdentifier("history-more")
                        }
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, NativePageMetrics.top(pageSize))
            .padding(.bottom, 24)
            .frame(maxWidth: NativePageMetrics.contentWidth, maxHeight: .infinity, alignment: .topLeading)
        }
        // NB: Together in the middle of a wide page.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Spinne.ink)
        .onAppear(perform: reload)
        .onChange(of: search) { _, _ in limit = 300; reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in reload() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history-window")
    }

    private func historyRow(_ visit: LBHistorySite) -> some View {
        let host = URL(string: visit.url)?.host() ?? visit.url
        return HStack(spacing: 14) {
            Text(visit.lastVisited.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(Spinne.ink2).frame(width: 52, alignment: .leading)
            Group {
                if let data = visit.faviconPNG, let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().interpolation(.high)
                } else {
                    Image(systemName: "globe").foregroundStyle(Spinne.ink3)
                }
            }
            .frame(width: 16, height: 16)
            Text(visit.title ?? visit.url).font(.system(size: 14)).lineLimit(1)
            Spacer(minLength: 12)
            Text(host).font(.system(size: 13)).foregroundStyle(Spinne.ink2).lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .contentShape(Rectangle())
        .onTapGesture { if let url = URL(string: visit.url) { openInBrowser(url) } }
        .contextMenu {
            Button("Open in New Tab") { if let url = URL(string: visit.url) { openInBrowser(url) } }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(visit.url, forType: .string)
            }
            Divider()
            Button("Remove from History") { LBCommandBarData.removeHistoryEntry(forURL: visit.url); reload() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(visit.title ?? visit.url)
        .accessibilityValue(visit.url)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { if let url = URL(string: visit.url) { openInBrowser(url) } }
        .accessibilityAction(named: "Remove from History") { LBCommandBarData.removeHistoryEntry(forURL: visit.url); reload() }
        .accessibilityIdentifier("history-row")
    }
}
