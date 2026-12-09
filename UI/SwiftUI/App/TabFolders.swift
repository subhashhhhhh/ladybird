/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import Foundation
import LadybirdBridge

// A folder of a Space's list (LAD-51): a name over tabs and other folders, which it can hide. A folder shows where its
// first tab is in the list, and its tabs follow one another there; an empty one shows at the end of what holds it.
struct TabFolder: Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var spaceID: String
    var parentID: String?
    var isCollapsed = false

    var record: SidebarStore.FolderRecord {
        SidebarStore.FolderRecord(id: id, name: name, space: spaceID, parent: parentID, collapsed: isCollapsed)
    }
}

// A row of the sidebar's list: a folder, or a tab, as deep as the folders that hold it.
enum SidebarListItem: Identifiable {
    case folder(TabFolder, depth: Int)
    case tab(TabModel, depth: Int)

    static func id(ofTab id: UInt64) -> String { "tab-\(id)" }

    var id: String {
        switch self {
        case .folder(let folder, _): "folder-\(folder.id)"
        case .tab(let tab, _): Self.id(ofTab: tab.id)
        }
    }

    var depth: Int {
        switch self {
        case .folder(_, let depth), .tab(_, let depth): depth
        }
    }

    var tab: TabModel? {
        if case .tab(let tab, _) = self { return tab }
        return nil
    }

    var folder: TabFolder? {
        if case .folder(let folder, _) = self { return folder }
        return nil
    }
}

extension WindowModel {
    func folders(inSpace spaceID: String) -> [TabFolder] {
        folders.filter { $0.spaceID == spaceID }
    }

    func folder(_ id: String?) -> TabFolder? {
        guard let id else { return nil }
        return folders.first { $0.id == id }
    }

    // The folder and the folders that hold it, the outermost first.
    func folderPath(_ id: String?) -> [TabFolder] {
        var path: [TabFolder] = []
        var current = folder(id)
        while let folder = current, !path.contains(where: { $0.id == folder.id }) {
            path.insert(folder, at: 0)
            current = self.folder(folder.parentID)
        }
        return path
    }

    // What a menu calls a folder: its name, after those of the folders that hold it.
    func folderTitle(_ id: String) -> String {
        folderPath(id).map(\.name).joined(separator: " › ")
    }

    // Whether the folder is the other or holds it, however deep.
    func folder(_ id: String, contains other: String?) -> Bool {
        folderPath(other).contains { $0.id == id }
    }

    // The active Space's list as rows: each folder where its first tab is, then its tabs and folders, and the empty
    // ones at the end of what holds them. With all, the tabs of hidden folders too; otherwise, of those only the tab the
    // window shows.
    // NB: Of another Space too, as its list slides in beside the shown one while the user swipes to it (LAD-62).
    func sidebarItems(all: Bool = false, space spaceID: String? = nil) -> [SidebarListItem] {
        let space = spaceID ?? activeSpaceID
        let listTabs = tabs(inSpace: space)
        let spaceFolders = folders(inSpace: space)
        var children: [String: [SidebarListItem]] = [:]
        var placed = Set<String>()
        let root = ""

        func place(_ folder: TabFolder) {
            guard !placed.contains(folder.id) else { return }
            placed.insert(folder.id)
            let parent = folder.parentID.flatMap { id in spaceFolders.contains { $0.id == id } ? id : nil }
            if let parent, let parentFolder = spaceFolders.first(where: { $0.id == parent }) {
                place(parentFolder)
            }
            children[parent ?? root, default: []].append(.folder(folder, depth: 0))
        }

        for tab in listTabs {
            if let folder = spaceFolders.first(where: { $0.id == tab.folderID }) {
                place(folder)
                children[folder.id, default: []].append(.tab(tab, depth: 0))
            } else {
                children[root, default: []].append(.tab(tab, depth: 0))
            }
        }
        for folder in spaceFolders {
            place(folder)
        }

        var items: [SidebarListItem] = []
        var emittedSplits = Set<String>()
        func walk(_ key: String, depth: Int, hidden: Bool) {
            for child in children[key] ?? [] {
                switch child {
                case .folder(let folder, _):
                    if !hidden || all {
                        items.append(.folder(folder, depth: depth))
                    }
                    walk(folder.id, depth: depth + 1, hidden: hidden || folder.isCollapsed)
                case .tab(let tab, _):
                    // NB: The tabs of a split follow one another, where the first of them is, each a row of its own.
                    //     The sidebar's rows are all of one kind, which keeps them alive for assistive apps.
                    if let split = split(containing: tab.id) {
                        if emittedSplits.contains(split.id) { continue }
                        emittedSplits.insert(split.id)
                        let members = split.tabIDs.compactMap { id in listTabs.first { $0.id == id } }
                        let shown = !hidden || all || members.contains { $0.id == selectedTabID }
                        for member in members where shown {
                            items.append(.tab(member, depth: depth))
                        }
                        continue
                    }
                    if !hidden || all || tab.id == selectedTabID {
                        items.append(.tab(tab, depth: depth))
                    }
                }
            }
        }
        walk(root, depth: 0, hidden: false)
        return items
    }

    // The Space's tabs take the order the folders give them, so that a folder's tabs follow one another.
    func arrangeFolders() {
        reorderList(sidebarItems(all: true).compactMap(\.tab))
    }

    // MARK: Changes

    // A new folder in the active Space, holding the tab if there is one, where the tab was; otherwise at the end. Its
    // name is asked for at once.
    @discardableResult
    func newFolder(with tab: TabModel? = nil, inside parentID: String? = nil) -> TabFolder {
        let parent = parentID ?? tab?.folderID
        let folder = TabFolder(name: uniqueFolderName("New Folder"), spaceID: tab?.spaceID ?? activeSpaceID, parentID: parent)
        folders.append(folder)
        if let tab, !tab.isPinned {
            tab.folderID = folder.id
        }
        arrangeFolders()
        renamingFolderID = folder.id
        saveSidebar()
        return folder
    }

    private func uniqueFolderName(_ base: String) -> String {
        let names = Set(folders(inSpace: activeSpaceID).map { $0.name.lowercased() })
        if !names.contains(base.lowercased()) { return base }
        var number = 2
        while names.contains("\(base) \(number)".lowercased()) {
            number += 1
        }
        return "\(base) \(number)"
    }

    // The tab goes to the end of the folder, or out of every folder with nil, to the end of the list.
    func move(_ tab: TabModel, toFolder folderID: String?) {
        guard !tab.isPinned, tab.folderID != folderID else { return }
        if let folderID, folder(folderID)?.spaceID != tab.spaceID { return }
        tab.folderID = folderID
        var order = listTabs.filter { $0.id != tab.id }
        // NB: After the folder's last tab, however deep; arranging then puts it with the folder's own tabs.
        let insideIndex = folderID.flatMap { id in order.lastIndex { self.folder(id, contains: $0.folderID) } }
        order.insert(tab, at: insideIndex.map { $0 + 1 } ?? order.endIndex)
        reorderList(order)
        if let folderID {
            setFolder(folderID, collapsed: false)
        }
        arrangeFolders()
        saveSidebar()
    }

    func renameFolder(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = trimmed
        saveSidebar()
    }

    func setFolder(_ id: String, collapsed: Bool) {
        guard let index = folders.firstIndex(where: { $0.id == id }), folders[index].isCollapsed != collapsed else { return }
        folders[index].isCollapsed = collapsed
        saveSidebar()
    }

    func toggleFolder(_ id: String) {
        guard let folder = folder(id) else { return }
        setFolder(id, collapsed: !folder.isCollapsed)
    }

    // The folder goes; what it held goes to the folder that held it, in its place.
    func deleteFolder(_ id: String) {
        guard let folder = folder(id) else { return }
        for tab in tabs where tab.folderID == id {
            tab.folderID = folder.parentID
        }
        for index in folders.indices where folders[index].parentID == id {
            folders[index].parentID = folder.parentID
        }
        folders.removeAll { $0.id == id }
        if renamingFolderID == id {
            renamingFolderID = nil
        }
        arrangeFolders()
        saveSidebar()
    }

    // Moves a tab's row to before another row (or to the end, with the row count), as the list's drag does. The tab
    // joins the folder of the row it lands above: that row's folder if it's a tab, the folder holding it if it's a
    // folder's row. At the end, it's in no folder. A folder's row stays where its tabs put it.
    func moveSidebarItem(from source: Int, to destination: Int) {
        let shown = sidebarItems()
        guard shown.indices.contains(source), let dragged = shown[source].tab, destination != source, destination != source + 1 else { return }
        // A tab of a split moves with the rest of it.
        let moving = split(containing: dragged.id).map { split in split.tabIDs.compactMap { id in listTabs.first { $0.id == id } } } ?? [dragged]
        let movingIDs = Set(moving.map(\.id))
        var folderID: String?
        if destination < shown.count {
            switch shown[destination] {
            case .tab(let below, _): folderID = below.folderID
            case .folder(let below, _): folderID = below.parentID
            }
        }
        // NB: Over every row, as a hidden folder's tabs are in the list too.
        // NB: Over every row, as a hidden folder's tabs are in the list too. The moving tabs go before the row they
        //     land above, or at the end; a split's own rows are no place to land inside of.
        let all = sidebarItems(all: true)
        var landing = destination < shown.count ? shown[destination].id : nil
        if let below = destination < shown.count ? shown[destination].tab : nil, movingIDs.contains(below.id) { return }
        if let below = destination < shown.count ? shown[destination].tab : nil, let split = split(containing: below.id), split.tabIDs.first != below.id {
            // Into the middle of another split: before it instead.
            landing = split.tabIDs.first.map(SidebarListItem.id(ofTab:))
        }
        var rest = all.filter { item in item.tab.map { !movingIDs.contains($0.id) } ?? true }
        let target = landing.flatMap { id in rest.firstIndex { $0.id == id } } ?? rest.count
        rest.insert(contentsOf: moving.map { SidebarListItem.tab($0, depth: 0) }, at: target)
        for tab in moving {
            tab.folderID = folderID
        }
        reorderList(rest.compactMap(\.tab))
        arrangeFolders()
        saveSidebar()
    }

    // MARK: Keeping them right

    // A tab that came from elsewhere keeps no folder that isn't of this window, in its Space.
    func dropUnknownFolder(of tab: TabModel) {
        guard let folderID = tab.folderID else { return }
        if tab.isPinned || folder(folderID)?.spaceID != tab.spaceID {
            tab.folderID = nil
        }
    }

    func deleteFolders(inSpace spaceID: String) {
        folders.removeAll { $0.spaceID == spaceID }
    }
}
