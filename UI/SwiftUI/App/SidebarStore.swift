/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import Foundation
import LadybirdBridge

// What the sidebar keeps beside the session store (Sessions.db), which has no place for it: the address each pinned
// tile was pinned at, by the tab's ID in the store. In <profile data>/Sidebar.json, or in memory only for a profile
// that keeps no sessions.
@MainActor
final class SidebarStore {
    static let shared = SidebarStore()

    private struct Contents: Codable {
        var pinnedURLs: [String: String] = [:]
    }

    private var contents = Contents()
    private var isLoaded = false

    private var fileURL: URL? {
        LBSession.dataDirectory.map { URL(fileURLWithPath: $0).appendingPathComponent("Sidebar.json") }
    }

    private func loadIfNeeded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        contents = (try? JSONDecoder().decode(Contents.self, from: data)) ?? Contents()
    }

    private func save() {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(contents) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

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
        save()
    }
}
