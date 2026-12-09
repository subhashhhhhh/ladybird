/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import Foundation
import LadybirdBridge
import SQLite3

// Importing bookmarks and history from other browsers (LAD-20): finding their profiles on this Mac, and reading their
// files, which stay as they are. Databases are copied first, as their browser may have them open.
//
// For the tester's checks, launch with -LadybirdImportHome <folder> to look for the other browsers there, as if it were
// the home folder, instead of in the user's own.
enum BrowserImport {
    enum Family {
        case chromium
        case firefox
        case safari
    }

    // One profile of one browser that has something to import.
    struct Source: Identifiable, Hashable {
        let browser: String
        let profile: String?
        let family: Family
        let directory: URL

        var id: String { directory.path }
        var name: String { profile.map { "\(browser) — \($0)" } ?? browser }
    }

    struct Bookmark {
        var title: String
        var url: String?
        var dateAdded: Date?
        var children: [Bookmark] = []
        var isFolder: Bool { url == nil }

        var bookmarkCount: Int { isFolder ? children.reduce(0) { $0 + $1.bookmarkCount } : 1 }
    }

    struct Visit {
        let url: String
        let title: String
        let date: Date
    }

    enum ImportError: LocalizedError {
        // macOS keeps Safari's files from apps without Full Disk Access.
        case needsFullDiskAccess
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case .needsFullDiskAccess: "Spinne needs Full Disk Access to read Safari’s bookmarks and history."
            case .unreadable(let what): "Couldn’t read \(what)."
            }
        }
    }

    // The most recent pages taken from a history: about as much as Chrome keeps (90 days).
    static let maximumVisits = 20_000

    static var home: URL {
        if let override = UserDefaults.standard.string(forKey: "LadybirdImportHome"), !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private static var applicationSupport: URL { home.appending(path: "Library/Application Support", directoryHint: .isDirectory) }

    // MARK: Finding profiles

    // Chromium's browsers, by where they keep their profiles.
    private static let chromiumBrowsers: [(name: String, path: String)] = [
        ("Chrome", "Google/Chrome"),
        ("Arc", "Arc/User Data"),
        ("Brave", "BraveSoftware/Brave-Browser"),
        ("Edge", "Microsoft Edge"),
        ("Vivaldi", "Vivaldi"),
        ("Chromium", "Chromium"),
    ]

    static func findSources() -> [Source] {
        var sources: [Source] = []
        let manager = FileManager.default
        for browser in chromiumBrowsers {
            let root = applicationSupport.appending(path: browser.path, directoryHint: .isDirectory)
            let names = chromiumProfileNames(in: root)
            guard let entries = try? manager.contentsOfDirectory(atPath: root.path) else { continue }
            let profiles = entries.filter { $0 == "Default" || $0.hasPrefix("Profile ") }.sorted { a, b in
                a == "Default" || (b != "Default" && a.localizedStandardCompare(b) == .orderedAscending)
            }
            for profile in profiles {
                let directory = root.appending(path: profile, directoryHint: .isDirectory)
                guard ["Bookmarks", "History"].contains(where: { manager.fileExists(atPath: directory.appending(path: $0).path) }) else { continue }
                sources.append(Source(browser: browser.name, profile: profiles.count > 1 ? (names[profile] ?? profile) : nil, family: .chromium, directory: directory))
            }
        }
        let firefoxProfiles = applicationSupport.appending(path: "Firefox/Profiles", directoryHint: .isDirectory)
        if let entries = try? manager.contentsOfDirectory(atPath: firefoxProfiles.path) {
            let profiles = entries.sorted().filter { manager.fileExists(atPath: firefoxProfiles.appending(path: "\($0)/places.sqlite").path) }
            for profile in profiles {
                // NB: A profile's folder is "<random>.<name>".
                let name = profile.split(separator: ".", maxSplits: 1).last.map(String.init) ?? profile
                sources.append(Source(browser: "Firefox", profile: profiles.count > 1 ? name : nil, family: .firefox, directory: firefoxProfiles.appending(path: profile, directoryHint: .isDirectory)))
            }
        }
        // NB: Safari is always offered on a Mac: whether its files can be read is only known once it is chosen.
        sources.append(Source(browser: "Safari", profile: nil, family: .safari, directory: home.appending(path: "Library/Safari", directoryHint: .isDirectory)))
        return sources
    }

    // The names the user gave Chromium's profiles, by folder, from its Local State.
    private static func chromiumProfileNames(in root: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: root.appending(path: "Local State")),
            let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let profile = state["profile"] as? [String: Any],
            let cache = profile["info_cache"] as? [String: Any] else { return [:] }
        var names: [String: String] = [:]
        for (folder, info) in cache {
            if let name = (info as? [String: Any])?["name"] as? String, !name.isEmpty {
                names[folder] = name
            }
        }
        return names
    }

    // MARK: Reading

    static func readBookmarks(from source: Source) throws -> [Bookmark] {
        switch source.family {
        case .chromium: try readChromiumBookmarks(source.directory.appending(path: "Bookmarks"))
        case .firefox: try readFirefoxBookmarks(source.directory.appending(path: "places.sqlite"))
        case .safari: try readSafariBookmarks(source.directory.appending(path: "Bookmarks.plist"))
        }
    }

    static func readHistory(from source: Source) throws -> [Visit] {
        switch source.family {
        case .chromium:
            // NB: Times are microseconds since 1601.
            try query(source.directory.appending(path: "History"),
                "SELECT url, title, last_visit_time FROM urls WHERE hidden = 0 AND last_visit_time > 0 ORDER BY last_visit_time DESC LIMIT \(maximumVisits)") { row in
                Visit(url: row.text(0), title: row.text(1), date: Date(timeIntervalSince1970: row.double(2) / 1_000_000 - 11_644_473_600))
            }
        case .firefox:
            // NB: Times are microseconds since 1970.
            try query(source.directory.appending(path: "places.sqlite"),
                "SELECT url, title, last_visit_date FROM moz_places WHERE hidden = 0 AND last_visit_date IS NOT NULL ORDER BY last_visit_date DESC LIMIT \(maximumVisits)") { row in
                Visit(url: row.text(0), title: row.text(1), date: Date(timeIntervalSince1970: row.double(2) / 1_000_000))
            }
        case .safari:
            // NB: Times are seconds since 2001. A page's title is its latest visit's.
            try query(source.directory.appending(path: "History.db"),
                "SELECT i.url, (SELECT title FROM history_visits WHERE history_item = i.id ORDER BY visit_time DESC LIMIT 1), MAX(v.visit_time) AS last FROM history_items i JOIN history_visits v ON v.history_item = i.id GROUP BY i.id ORDER BY last DESC LIMIT \(maximumVisits)") { row in
                Visit(url: row.text(0), title: row.text(1), date: Date(timeIntervalSinceReferenceDate: row.double(2)))
            }
        }
    }

    private static func readChromiumBookmarks(_ file: URL) throws -> [Bookmark] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let data = try? Data(contentsOf: file),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let roots = root["roots"] as? [String: Any] else { throw ImportError.unreadable("the bookmarks") }
        func date(_ value: Any?) -> Date? {
            guard let string = value as? String, let microseconds = Double(string), microseconds > 0 else { return nil }
            return Date(timeIntervalSince1970: microseconds / 1_000_000 - 11_644_473_600)
        }
        func node(_ object: [String: Any]) -> Bookmark? {
            let title = object["name"] as? String ?? ""
            if object["type"] as? String == "url" {
                guard let url = object["url"] as? String else { return nil }
                return Bookmark(title: title, url: url, dateAdded: date(object["date_added"]))
            }
            let children = (object["children"] as? [[String: Any]] ?? []).compactMap(node)
            return Bookmark(title: title, url: nil, dateAdded: date(object["date_added"]), children: children)
        }
        // The bar's bookmarks come first, as they are the ones used most, then the others, each in a folder.
        return [("bookmark_bar", "Bookmarks Bar"), ("other", "Other Bookmarks"), ("synced", "Mobile Bookmarks")].compactMap { key, title in
            guard let object = roots[key] as? [String: Any], var folder = node(object), !folder.children.isEmpty else { return nil }
            folder.title = title
            return folder
        }
    }

    private static func readFirefoxBookmarks(_ file: URL) throws -> [Bookmark] {
        struct Row {
            let id: Int64
            let parent: Int64
            let type: Int64
            let title: String
            let url: String?
            let dateAdded: Double
        }
        let rows = try query(file,
            "SELECT b.id, b.parent, b.type, IFNULL(b.title, ''), p.url, IFNULL(b.dateAdded, 0) FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id = b.fk ORDER BY b.parent, b.position") { row in
            Row(id: row.int(0), parent: row.int(1), type: row.int(2), title: row.text(3), url: row.optionalText(4), dateAdded: row.double(5))
        }
        let roots = try query(file, "SELECT guid, id FROM moz_bookmarks WHERE parent = (SELECT id FROM moz_bookmarks WHERE guid = 'root________')") { row in
            (guid: row.text(0), id: row.int(1))
        }
        let childrenByParent = Dictionary(grouping: rows, by: \.parent)
        func build(_ parent: Int64) -> [Bookmark] {
            (childrenByParent[parent] ?? []).compactMap { row in
                let date = row.dateAdded > 0 ? Date(timeIntervalSince1970: row.dateAdded / 1_000_000) : nil
                switch row.type {
                case 1:
                    // NB: "place:" bookmarks are Firefox's saved searches of its own history.
                    guard let url = row.url, !url.hasPrefix("place:") else { return nil }
                    return Bookmark(title: row.title, url: url, dateAdded: date)
                case 2:
                    return Bookmark(title: row.title, url: nil, dateAdded: date, children: build(row.id))
                default:
                    return nil
                }
            }
        }
        // The toolbar's first, then the menu's, the others' and the phone's. Tags are not bookmarks.
        return [("toolbar_____", "Bookmarks Toolbar"), ("menu________", "Bookmarks Menu"), ("unfiled_____", "Other Bookmarks"), ("mobile______", "Mobile Bookmarks")].compactMap { guid, title in
            guard let root = roots.first(where: { $0.guid == guid }) else { return nil }
            let children = build(root.id)
            return children.isEmpty ? nil : Bookmark(title: title, url: nil, dateAdded: nil, children: children)
        }
    }

    private static func readSafariBookmarks(_ file: URL) throws -> [Bookmark] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw ImportError.needsFullDiskAccess
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ImportError.unreadable("Safari’s bookmarks")
        }
        func node(_ object: [String: Any]) -> Bookmark? {
            switch object["WebBookmarkType"] as? String {
            case "WebBookmarkTypeLeaf":
                guard let url = object["URLString"] as? String else { return nil }
                let title = (object["URIDictionary"] as? [String: Any])?["title"] as? String ?? url
                return Bookmark(title: title, url: url, dateAdded: nil)
            case "WebBookmarkTypeList":
                var title = object["Title"] as? String ?? ""
                switch title {
                case "BookmarksBar": title = "Favorites"
                case "BookmarksMenu": title = "Bookmarks Menu"
                case "com.apple.ReadingList": title = "Reading List"
                default: break
                }
                let children = (object["Children"] as? [[String: Any]] ?? []).compactMap(node)
                return children.isEmpty ? nil : Bookmark(title: title, url: nil, dateAdded: nil, children: children)
            default:
                // NB: Proxies are Safari's links to its History and Reading List views.
                return nil
            }
        }
        return (root["Children"] as? [[String: Any]] ?? []).compactMap(node)
    }

    // MARK: SQLite

    struct Row {
        fileprivate let statement: OpaquePointer

        func text(_ column: Int32) -> String { optionalText(column) ?? "" }
        func optionalText(_ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }
        func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        func int(_ column: Int32) -> Int64 { sqlite3_column_int64(statement, column) }
    }

    // Runs a query on a copy of the database, and its write-ahead log, so that the browser that has it open is left
    // alone, and a lock it holds doesn't stop us.
    private static func query<T>(_ file: URL, _ sql: String, _ row: (Row) -> T) throws -> [T] {
        let manager = FileManager.default
        guard manager.isReadableFile(atPath: file.path) || !manager.fileExists(atPath: file.path) else {
            throw file.path.contains("/Library/Safari/") ? ImportError.needsFullDiskAccess : ImportError.unreadable(file.lastPathComponent)
        }
        guard manager.fileExists(atPath: file.path) else { return [] }
        let copyDirectory = manager.temporaryDirectory.appending(path: "spinne-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: copyDirectory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: copyDirectory) }
        let copy = copyDirectory.appending(path: file.lastPathComponent)
        do {
            try manager.copyItem(at: file, to: copy)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw file.path.contains("/Library/Safari/") ? ImportError.needsFullDiskAccess : ImportError.unreadable(file.lastPathComponent)
        }
        for suffix in ["-wal", "-shm"] {
            let companion = URL(fileURLWithPath: file.path + suffix)
            if manager.fileExists(atPath: companion.path) {
                try? manager.copyItem(at: companion, to: URL(fileURLWithPath: copy.path + suffix))
            }
        }
        var database: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let database else {
            sqlite3_close(database)
            throw ImportError.unreadable(file.lastPathComponent)
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw ImportError.unreadable(file.lastPathComponent)
        }
        defer { sqlite3_finalize(statement) }
        var rows: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(row(Row(statement: statement)))
        }
        return rows
    }

    // MARK: What was imported before

    // The newest visit taken from each source, by its folder, so that importing its history again takes only what is
    // newer and never doubles it. Kept in the profile, as Imports.json.
    private static var importsFile: URL? {
        LBSession.dataDirectory.map { URL(fileURLWithPath: $0).appending(path: "Imports.json") }
    }

    @MainActor
    static func lastImportedVisit(from source: Source) -> Date? {
        guard let file = importsFile, let data = try? Data(contentsOf: file),
            let dates = try? JSONDecoder().decode([String: Double].self, from: data), let seconds = dates[source.id] else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    @MainActor
    static func setLastImportedVisit(_ date: Date, from source: Source) {
        guard let file = importsFile else { return }
        var dates = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:]
        dates[source.id] = date.timeIntervalSince1970
        if let data = try? JSONEncoder().encode(dates) {
            try? data.write(to: file, options: .atomic)
        }
    }

    // MARK: Writing

    // Bookmarks.json's own form, for LBImport.
    static func json(for bookmarks: [Bookmark]) -> String {
        func jsonObject(_ bookmark: Bookmark) -> [String: Any] {
            var object: [String: Any] = ["id": UUID().uuidString.lowercased(), "title": bookmark.title]
            if let date = bookmark.dateAdded {
                object["dateAdded"] = Int64(date.timeIntervalSince1970 * 1000)
            }
            if let url = bookmark.url {
                object["type"] = "bookmark"
                object["url"] = url
            } else {
                object["type"] = "folder"
                object["children"] = bookmark.children.map(jsonObject)
            }
            return object
        }
        let data = (try? JSONSerialization.data(withJSONObject: bookmarks.map(jsonObject))) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
