/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import Foundation
import LadybirdBridge

// What the sidebar keeps beside the session store (Sessions.db), which has no place for it: the address each pinned
// tile was pinned at, and each window's Spaces with the Space of each tab, by the IDs the store gives windows and tabs.
// In <profile data>/Sidebar.json, or in memory only for a profile that keeps no sessions.
//
// It keeps no more than the store does: what an open window needs, and for the tabs and windows that ⇧⌘T can still
// bring back, their Space, as many as the store keeps closed.
@MainActor
final class SidebarStore {
    static let shared = SidebarStore()

    struct SpaceRecord: Codable, Equatable {
        var id: String
        var name: String
        var icon: String
        var theme: String
        // The container that keeps the Space's sites apart, if it has one (LAD-26). Files written before have none.
        var container: String?
    }

    struct FolderRecord: Codable, Equatable {
        var id: String
        var name: String
        var space: String
        var parent: String?
        var collapsed: Bool
    }

    struct WindowRecord: Codable, Equatable {
        var spaces: [SpaceRecord] = []
        var activeSpace: String = ""
        // The tab each Space showed last, by the tab's ID in the store.
        var lastShown: [String: Int64] = [:]
        // The Space of each tab of the list, by the tab's ID in the store.
        var tabSpaces: [String: String] = [:]
        // The folders of the Spaces' lists, and the folder of each tab in one (LAD-51).
        var folders: [FolderRecord] = []
        var tabFolders: [String: String] = [:]
        // The container of each tab opened in one of the user's own (LAD-27), tiles too, by the tab's ID in the store.
        // A tab that isn't here is in its Space's.
        var tabContainers: [String: String] = [:]

        init() {}

        // NB: Files written before folders have none.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            spaces = try container.decodeIfPresent([SpaceRecord].self, forKey: .spaces) ?? []
            activeSpace = try container.decodeIfPresent(String.self, forKey: .activeSpace) ?? ""
            lastShown = try container.decodeIfPresent([String: Int64].self, forKey: .lastShown) ?? [:]
            tabSpaces = try container.decodeIfPresent([String: String].self, forKey: .tabSpaces) ?? [:]
            folders = try container.decodeIfPresent([FolderRecord].self, forKey: .folders) ?? []
            tabFolders = try container.decodeIfPresent([String: String].self, forKey: .tabFolders) ?? [:]
            tabContainers = try container.decodeIfPresent([String: String].self, forKey: .tabContainers) ?? [:]
        }
    }

    struct ClosedTabRecord: Codable, Equatable {
        var tabID: Int64
        var space: String
        // Where it was among its Space's tabs, to go back there.
        var position: Int?
        // The container of the user's it was opened in, if any (LAD-27).
        var container: String?
    }

    // A container the user made (LAD-27): tabs opened in it keep their cookies, storage and caches apart from all
    // others. Its ID names its data in the profile, and never changes.
    struct ContainerRecord: Codable, Equatable {
        var id: String
        var name: String
        var color: String
        var icon: String
    }

    // A site that always opens in a Space (LAD-27): the Space's container if it keeps its sites apart, else its name.
    struct SiteRuleRecord: Codable, Equatable {
        var site: String
        var spaceName: String
        var container: String?
    }

    private struct Contents: Codable {
        var pinnedURLs: [String: String] = [:]
        var siteRules: [SiteRuleRecord] = []
        var containers: [ContainerRecord] = []
        var windows: [String: WindowRecord] = [:]
        // Closed windows and tabs ⇧⌘T may bring back, the most recently closed last.
        var closedWindows: [String: WindowRecord] = [:]
        var closedWindowOrder: [String] = []
        var closedTabs: [ClosedTabRecord] = []
        // The Spaces of the window used last, whether or not it had a tab: a window is only kept by its ID in the
        // session store, which it has from its first tab on, and a launch with no window to restore starts from these.
        var lastSpaces: WindowRecord?

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pinnedURLs = try container.decodeIfPresent([String: String].self, forKey: .pinnedURLs) ?? [:]
            windows = try container.decodeIfPresent([String: WindowRecord].self, forKey: .windows) ?? [:]
            closedWindows = try container.decodeIfPresent([String: WindowRecord].self, forKey: .closedWindows) ?? [:]
            closedWindowOrder = try container.decodeIfPresent([String].self, forKey: .closedWindowOrder) ?? []
            closedTabs = try container.decodeIfPresent([ClosedTabRecord].self, forKey: .closedTabs) ?? []
            siteRules = try container.decodeIfPresent([SiteRuleRecord].self, forKey: .siteRules) ?? []
            lastSpaces = try container.decodeIfPresent(WindowRecord.self, forKey: .lastSpaces)
            containers = try container.decodeIfPresent([ContainerRecord].self, forKey: .containers) ?? []
        }
    }

    // As many as the store keeps (MAX_CLOSED_TABS and MAX_CLOSED_WINDOWS in UI/Qt/SessionStore.cpp).
    private static let maximumClosedTabs = 25
    private static let maximumClosedWindows = 5

    private var contents = Contents()
    private var isLoaded = false
    private var saveIsScheduled = false

    private var fileURL: URL? {
        LBSession.dataDirectory.map { URL(fileURLWithPath: $0).appendingPathComponent("Sidebar.json") }
    }

    // Whether the file has been read, which it can't be before the profile's folder is known.
    var isReady: Bool {
        loadIfNeeded()
        return isLoaded
    }

    private func loadIfNeeded() {
        // NB: Not before the profile's folder is known: the store would count as read with nothing in it, and the next
        //     save would write that over the file.
        guard !isLoaded, let fileURL else { return }
        isLoaded = true
        guard let data = try? Data(contentsOf: fileURL) else { return }
        contents = (try? JSONDecoder().decode(Contents.self, from: data)) ?? Contents()
        spacesOfLastRun = contents.lastSpaces
    }

    // What the file had for lastSpaces when this run read it: a window of this run may keep its own before the first
    // window asks what the last run left.
    private var spacesOfLastRun: WindowRecord?

    // NB: Changes that come together (a tab moved, then shown) are written once, a moment later.
    private func scheduleSave() {
        guard fileURL != nil, !saveIsScheduled else { return }
        saveIsScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    func saveNow() {
        saveIsScheduled = false
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(contents) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: Site rules (LAD-27)

    var siteRules: [SiteRuleRecord] {
        get {
            loadIfNeeded()
            return contents.siteRules
        }
        set {
            loadIfNeeded()
            contents.siteRules = newValue
            scheduleSave()
        }
    }

    var containers: [ContainerRecord] {
        get {
            loadIfNeeded()
            return contents.containers
        }
        set {
            loadIfNeeded()
            guard contents.containers != newValue else { return }
            contents.containers = newValue
            scheduleSave()
        }
    }

    // MARK: Launch

    // The launch keeps only what the windows it restores need; the windows it doesn't restore were left open by a run
    // that ended unexpectedly, and may still come back from the store's closed windows.
    func launchRestores(windowIDs: [Int64], tabIDs: [Int64]) {
        loadIfNeeded()
        let restored = Set(windowIDs.map(String.init))
        for (key, record) in contents.windows where !restored.contains(key) {
            keepClosedWindow(record, key: key)
        }
        contents.windows = contents.windows.filter { restored.contains($0.key) }
        let tabs = Set(tabIDs.map(String.init))
        contents.pinnedURLs = contents.pinnedURLs.filter { tabs.contains($0.key) }
        scheduleSave()
    }

    // MARK: Pinned tiles

    func pinnedURL(forSessionTab tabID: Int64) -> URL? {
        guard tabID != 0 else { return nil }
        loadIfNeeded()
        return contents.pinnedURLs[String(tabID)].flatMap(URL.init(string:))
    }

    // Nil when the tab is no longer pinned.
    func setPinnedURL(_ url: URL?, forSessionTab tabID: Int64) {
        guard tabID != 0 else { return }
        loadIfNeeded()
        let key = String(tabID)
        guard contents.pinnedURLs[key] != url?.absoluteString else { return }
        contents.pinnedURLs[key] = url?.absoluteString
        scheduleSave()
    }

    // MARK: Spaces

    // The Spaces a launch with no window to restore starts from: those of the window used last.
    // NB: A file written before these were kept has none. Then they are those of the window closed last that had more
    //     than the Space every window opens with, so Spaces lost to that are found again.
    var lastSpaces: WindowRecord? {
        loadIfNeeded()
        if let kept = spacesOfLastRun {
            return kept
        }
        for key in contents.closedWindowOrder.reversed() {
            guard let record = contents.closedWindows[key] else { continue }
            let isUntouched = record.spaces.count == 1 && record.spaces[0].name == "Personal" && record.spaces[0].theme == "forest"
                && record.spaces[0].container == nil
            if !record.spaces.isEmpty, !isUntouched {
                return record
            }
        }
        return nil
    }

    // The Spaces of the window that saved last in this run or before it: what a window opened while no other is open
    // starts from, as after the last window was closed.
    var keptSpaces: WindowRecord? {
        loadIfNeeded()
        return contents.lastSpaces
    }

    func setLastSpaces(_ record: WindowRecord) {
        loadIfNeeded()
        guard contents.lastSpaces != record else { return }
        contents.lastSpaces = record
        scheduleSave()
    }

    func window(_ windowID: Int64) -> WindowRecord? {
        guard windowID != 0 else { return nil }
        loadIfNeeded()
        return contents.windows[String(windowID)]
    }

    func setWindow(_ record: WindowRecord, for windowID: Int64) {
        guard windowID != 0 else { return }
        loadIfNeeded()
        let key = String(windowID)
        guard contents.windows[key] != record else { return }
        contents.windows[key] = record
        scheduleSave()
    }

    // The window closed: ⇧⌘T may bring it back as long as the store keeps it, and then its Spaces with it.
    func windowClosed(_ windowID: Int64) {
        guard windowID != 0 else { return }
        loadIfNeeded()
        let key = String(windowID)
        if let record = contents.windows.removeValue(forKey: key) {
            keepClosedWindow(record, key: key)
        }
        scheduleSave()
    }

    private func keepClosedWindow(_ record: WindowRecord, key: String) {
        contents.closedWindows[key] = record
        contents.closedWindowOrder.removeAll { $0 == key }
        contents.closedWindowOrder.append(key)
        while contents.closedWindowOrder.count > Self.maximumClosedWindows {
            contents.closedWindows.removeValue(forKey: contents.closedWindowOrder.removeFirst())
        }
    }

    // A closed window comes back (⇧⌘T, or the offer after a crash): its Spaces, once.
    func takeClosedWindow(_ windowID: Int64) -> WindowRecord? {
        guard windowID != 0 else { return nil }
        loadIfNeeded()
        let key = String(windowID)
        contents.closedWindowOrder.removeAll { $0 == key }
        defer { scheduleSave() }
        return contents.closedWindows.removeValue(forKey: key)
    }

    // A tab closed for ⇧⌘T: its Space is kept while the store may bring it back. A tab closed for good keeps nothing.
    func tabClosed(_ tabID: Int64, space: String?, position: Int? = nil, container: String? = nil, keepForReopening: Bool) {
        guard tabID != 0 else { return }
        loadIfNeeded()
        contents.pinnedURLs.removeValue(forKey: String(tabID))
        contents.closedTabs.removeAll { $0.tabID == tabID }
        if keepForReopening, let space {
            contents.closedTabs.append(ClosedTabRecord(tabID: tabID, space: space, position: position, container: container))
            if contents.closedTabs.count > Self.maximumClosedTabs {
                contents.closedTabs.removeFirst(contents.closedTabs.count - Self.maximumClosedTabs)
            }
        }
        scheduleSave()
    }

    func takeClosedTab(_ tabID: Int64) -> ClosedTabRecord? {
        guard tabID != 0 else { return nil }
        loadIfNeeded()
        guard let index = contents.closedTabs.lastIndex(where: { $0.tabID == tabID }) else { return nil }
        defer { scheduleSave() }
        return contents.closedTabs.remove(at: index)
    }
}
