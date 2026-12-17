/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import CommonCrypto
import Foundation
import LadybirdBridge
import Security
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

    // A cookie as another browser kept it (LAD-22). Its domain has no leading dot.
    struct Cookie {
        var name: String
        var value: String
        var domain: String
        var hostOnly: Bool
        var path: String
        var expiry: Date?
        var creation: Date?
        var secure: Bool
        var httpOnly: Bool
        // 0 unset, 1 None, 2 Lax, 3 Strict, as LBImportedCookie.
        var sameSite: Int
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
        // A passwords file (LAD-21) that isn't an export Spinne knows, or that is broken. Its description never quotes
        // the file: every line of it holds a password.
        case unrecognizedPasswordFile
        case brokenPasswordFile(String)

        var errorDescription: String? {
            switch self {
            case .needsFullDiskAccess: "Spinne needs Full Disk Access to read Safari’s bookmarks and history."
            case .unreadable(let what): "Couldn’t read \(what)."
            case .unrecognizedPasswordFile: "That file isn’t a passwords export Spinne knows. Export the passwords as a CSV file from the other browser, and choose that."
            case .brokenPasswordFile(let problem): "Couldn’t read the passwords file: \(problem)."
            }
        }
    }

    // The most recent pages taken from a history: about as much as Chrome keeps (90 days).
    // NB: Every page, up to a bound that only guards against a damaged file (LAD-64).
    static let maximumVisits = 1_000_000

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
        // NB: Ardia keeps Chromium's profiles in a folder of its own data folder, named for its bundle (LAD-61).
        ("Ardia", "com.ardia.browser/Chromium"),
    ]

    // Firefox's browsers, by where they keep their profiles: Zen is Firefox's, under its own name (LAD-61).
    private static let firefoxBrowsers: [(name: String, path: String)] = [
        ("Firefox", "Firefox/Profiles"),
        ("Zen", "Zen/Profiles"),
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
        for browser in firefoxBrowsers {
            let firefoxProfiles = applicationSupport.appending(path: browser.path, directoryHint: .isDirectory)
            if let entries = try? manager.contentsOfDirectory(atPath: firefoxProfiles.path) {
                let profiles = entries.sorted().filter { manager.fileExists(atPath: firefoxProfiles.appending(path: "\($0)/places.sqlite").path) }
                for profile in profiles {
                    // NB: A profile's folder is "<random>.<name>".
                    let name = profile.split(separator: ".", maxSplits: 1).last.map(String.init) ?? profile
                    sources.append(Source(browser: browser.name, profile: profiles.count > 1 ? name : nil, family: .firefox, directory: firefoxProfiles.appending(path: profile, directoryHint: .isDirectory)))
                }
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
        func blob(_ column: Int32) -> Data {
            let count = Int(sqlite3_column_bytes(statement, column))
            guard count > 0, let pointer = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: pointer, count: count)
        }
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

    // MARK: Cookies (LAD-22)

    // The Keychain item each Chromium browser keeps the key to its cookies under. macOS asks the user before it gives
    // it to us.
    private static let safeStorageServices: [String: String] = [
        "Chrome": "Chrome Safe Storage",
        "Arc": "Arc Safe Storage",
        "Brave": "Brave Safe Storage",
        "Edge": "Microsoft Edge Safe Storage",
        "Vivaldi": "Vivaldi Safe Storage",
        "Chromium": "Chromium Safe Storage",
        // NB: Ardia's engine is branded Chromium, and keeps its key under Chromium's name.
        "Ardia": "Chromium Safe Storage",
    ]

    // What a browser holds, counted without decrypting anything and so without asking for its key (LAD-59): nil for
    // what can't be counted, as Safari's files without Full Disk Access, or passwords Spinne can only take from a file.
    struct Counts: Equatable {
        var bookmarks: Int?
        var history: Int?
        var passwords: Int?
        var cookieSites: Int?

        var isEmpty: Bool { [bookmarks, history, passwords, cookieSites].allSatisfy { ($0 ?? 0) == 0 } }
    }

    static func counts(for source: Source) -> Counts {
        func count(_ file: String, _ sql: String) -> Int? {
            (try? query(source.directory.appending(path: file), sql) { $0.int(0) })?.first.map(Int.init)
        }
        var counts = Counts()
        counts.bookmarks = (try? readBookmarks(from: source))?.reduce(0) { $0 + $1.bookmarkCount }
        switch source.family {
        case .chromium:
            counts.history = count("History", "SELECT COUNT(*) FROM urls WHERE hidden = 0 AND last_visit_time > 0").map { min($0, maximumVisits) }
            var logins = Set<String>()
            for file in ["Login Data", "Login Data For Account"] {
                let rows = try? query(source.directory.appending(path: file),
                    "SELECT origin_url, username_value FROM logins WHERE blacklisted_by_user = 0 AND origin_url LIKE 'http%'") { "\($0.text(0)) \($0.text(1))" }
                logins.formUnion(rows ?? [])
            }
            counts.passwords = logins.count
            counts.cookieSites = count("Cookies", "SELECT COUNT(DISTINCT LTRIM(host_key, '.')) FROM cookies")
        case .firefox:
            counts.history = count("places.sqlite", "SELECT COUNT(*) FROM moz_places WHERE hidden = 0 AND last_visit_date IS NOT NULL").map { min($0, maximumVisits) }
            counts.cookieSites = count("cookies.sqlite", "SELECT COUNT(DISTINCT LTRIM(host, '.')) FROM moz_cookies")
        case .safari:
            counts.history = count("History.db", "SELECT COUNT(*) FROM history_items").map { min($0, maximumVisits) }
        }
        return counts
    }

    // A container as Firefox or Zen keeps it (LAD-27): its number there, which its cookies are kept under, and its
    // name, colour and icon by their names there.
    struct ForeignContainer: Hashable, Sendable {
        var contextID: Int
        var name: String
        var color: String
        var icon: String
    }

    // The containers the user sees in a Firefox-family browser, from its containers.json. None for other browsers.
    static func readContainers(from source: Source) -> [ForeignContainer] {
        guard source.family == .firefox,
            let data = try? Data(contentsOf: source.directory.appending(path: "containers.json")),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let identities = root["identities"] as? [[String: Any]] else { return [] }
        // NB: The four a new profile starts with have no name of their own, only the key of a translated one.
        let builtIn = ["userContextPersonal.label": "Personal", "userContextWork.label": "Work",
            "userContextBanking.label": "Banking", "userContextShopping.label": "Shopping"]
        return identities.compactMap { identity in
            // NB: Not the browser's own, as the one its page thumbnails load in: those aren't public.
            guard identity["public"] as? Bool == true, let contextID = identity["userContextId"] as? Int, contextID > 0 else { return nil }
            let key = (identity["l10nId"] ?? identity["l10nID"]) as? String
            let name = ((identity["name"] as? String) ?? key.flatMap { builtIn[$0] } ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return ForeignContainer(contextID: contextID, name: name, color: identity["color"] as? String ?? "", icon: identity["icon"] as? String ?? "")
        }
    }

    // The cookies a Firefox-family browser keeps for one of its containers.
    static func readCookies(from source: Source, ofContainer container: ForeignContainer) throws -> [Cookie] {
        guard source.family == .firefox else { return [] }
        let now = Date()
        // NB: Exactly the container's, and of no partition: a cookie a site set while embedded in another stays there.
        return try readFirefoxCookies(source.directory.appending(path: "cookies.sqlite"), originAttributes: "^userContextId=\(container.contextID)")
            .filter { cookie in !cookie.domain.isEmpty && (cookie.expiry.map { $0 > now } ?? true) }
    }

    static func readCookies(from source: Source) throws -> [Cookie] {
        let now = Date()
        let cookies: [Cookie]
        switch source.family {
        case .chromium: cookies = try readChromiumCookies(source)
        case .firefox: cookies = try readFirefoxCookies(source.directory.appending(path: "cookies.sqlite"))
        case .safari: cookies = try readSafariCookies(home.appending(path: "Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"))
        }
        return cookies.filter { cookie in !cookie.domain.isEmpty && (cookie.expiry.map { $0 > now } ?? true) }
    }

    // NB: The domain a cookie is for: a leading dot means every subdomain too.
    private static func domain(_ host: String) -> (domain: String, hostOnly: Bool) {
        host.hasPrefix(".") ? (String(host.dropFirst()).lowercased(), false) : (host.lowercased(), true)
    }

    // NB: originAttributes is made here from a container's number alone, never from text of the profile's.
    private static func readFirefoxCookies(_ file: URL, originAttributes: String = "") throws -> [Cookie] {
        // NB: Only the cookies of no container and no partition, or of the one container asked for (LAD-27).
        try query(file, "SELECT host, name, value, path, expiry, isSecure, isHttpOnly, sameSite, creationTime FROM moz_cookies WHERE originAttributes = '\(originAttributes)'") { row in
            let (domain, hostOnly) = domain(row.text(0))
            // NB: Firefox keeps the expiry in seconds, and in milliseconds since version 135.
            let expiry = row.double(4)
            let sameSite: Int = switch row.int(7) {
            case 0: 1
            case 1: 2
            case 2: 3
            default: 0
            }
            return Cookie(name: row.text(1), value: row.text(2), domain: domain, hostOnly: hostOnly, path: row.text(3),
                expiry: expiry > 0 ? Date(timeIntervalSince1970: expiry > 100_000_000_000 ? expiry / 1000 : expiry) : nil,
                creation: Date(timeIntervalSince1970: row.double(8) / 1_000_000),
                secure: row.int(5) != 0, httpOnly: row.int(6) != 0, sameSite: sameSite)
        }
    }

    private static func readChromiumCookies(_ source: Source) throws -> [Cookie] {
        let manager = FileManager.default
        let file = [source.directory.appending(path: "Network/Cookies"), source.directory.appending(path: "Cookies")]
            .first { manager.fileExists(atPath: $0.path) }
        guard let file else { return [] }
        let version = (try? query(file, "SELECT value FROM meta WHERE key = 'version'") { Int($0.text(0)) ?? 0 })?.first ?? 0
        // NB: Partitioned cookies (CHIPS) belong to the site they were embedded in; ours would send them everywhere.
        let hasPartitions = (try? query(file, "SELECT 1 FROM pragma_table_info('cookies') WHERE name = 'top_frame_site_key'") { _ in true })?.isEmpty == false
        let partitionFilter = hasPartitions ? " WHERE top_frame_site_key = ''" : ""
        struct Row {
            let host: String
            let name: String
            let value: String
            let encrypted: Data
            let path: String
            let expires: Double
            let secure: Bool
            let httpOnly: Bool
            let sameSite: Int64
            let creation: Double
            let persistent: Bool
        }
        let rows = try query(file, "SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, samesite, creation_utc, is_persistent FROM cookies\(partitionFilter)") { row in
            Row(host: row.text(0), name: row.text(1), value: row.text(2), encrypted: row.blob(3), path: row.text(4), expires: row.double(5),
                secure: row.int(6) != 0, httpOnly: row.int(7) != 0, sameSite: row.int(8), creation: row.double(9), persistent: row.int(10) != 0)
        }
        guard !rows.isEmpty else { return [] }
        // NB: Only once there are cookies to decrypt: macOS asks the user for the key.
        var key: Data?
        if rows.contains(where: { !$0.encrypted.isEmpty }) {
            key = try chromiumCookieKey(for: source)
        }
        func time(_ microseconds: Double) -> Date? {
            microseconds > 0 ? Date(timeIntervalSince1970: microseconds / 1_000_000 - 11_644_473_600) : nil
        }
        return rows.compactMap { row in
            var value = row.value
            if !row.encrypted.isEmpty {
                guard let key, let decrypted = decryptChromiumValue(row.encrypted, key: key, stripsHostHash: version >= 24) else { return nil }
                value = decrypted
            }
            let (domain, hostOnly) = domain(row.host)
            let sameSite: Int = switch row.sameSite {
            case 0: 1
            case 1: 2
            case 2: 3
            default: 0
            }
            return Cookie(name: row.name, value: value, domain: domain, hostOnly: hostOnly, path: row.path,
                expiry: row.persistent ? time(row.expires) : nil, creation: time(row.creation),
                secure: row.secure, httpOnly: row.httpOnly, sameSite: sameSite)
        }
    }

    // The key Chromium encrypts cookies with, from its secret in the Keychain.
    private static func chromiumCookieKey(for source: Source) throws -> Data {
        var secret: Data?
        // NB: The tester's checks give the fixture's secret, and only with a fixture home, never the user's Keychain.
        if UserDefaults.standard.string(forKey: "LadybirdImportHome") != nil {
            secret = UserDefaults.standard.string(forKey: "LadybirdImportSafeStorageSecret").map { Data($0.utf8) }
        } else if let service = safeStorageServices[source.browser] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var result: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess {
                secret = result as? Data
            }
        }
        guard let secret else { throw ImportError.unreadable("\(source.browser)’s key for its cookies; it was not allowed, or there is none") }
        var key = Data(count: 16)
        let salt = Data("saltysalt".utf8)
        let status = key.withUnsafeMutableBytes { keyBytes in
            secret.withUnsafeBytes { secretBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secretBytes.baseAddress?.assumingMemoryBound(to: CChar.self), secret.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                        keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), 16)
                }
            }
        }
        guard status == kCCSuccess else { throw ImportError.unreadable("\(source.browser)’s cookies") }
        return key
    }

    // A "v10" value: AES-128-CBC, with an IV of spaces. Since version 24 of the database, the value starts with the
    // SHA-256 of its host, which is not part of it.
    private static func decryptChromiumValue(_ encrypted: Data, key: Data, stripsHostHash: Bool) -> String? {
        guard encrypted.count > 3, encrypted.prefix(3) == Data("v10".utf8) else { return nil }
        let ciphertext = encrypted.dropFirst(3)
        let iv = Data(repeating: 0x20, count: 16)
        var output = Data(count: ciphertext.count + kCCBlockSizeAES128)
        var length = 0
        let outputCapacity = output.count
        let status = output.withUnsafeMutableBytes { outputBytes in
            ciphertext.withUnsafeBytes { inputBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, key.count, ivBytes.baseAddress, inputBytes.baseAddress, ciphertext.count,
                            outputBytes.baseAddress, outputCapacity, &length)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        var plaintext = output.prefix(length)
        if stripsHostHash {
            guard plaintext.count >= 32 else { return nil }
            plaintext = plaintext.dropFirst(32)
        }
        return String(data: plaintext, encoding: .utf8)
    }

    // Safari's Cookies.binarycookies: pages of cookie records, as Apple's NSHTTPCookieStorage writes them. Big-endian
    // page sizes, little-endian records, times in seconds since 2001.
    private static func readSafariCookies(_ file: URL) throws -> [Cookie] {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw ImportError.needsFullDiskAccess
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
        let bytes = [UInt8](data)
        func bigEndian32(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
        }
        func littleEndian32(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
        }
        func double(_ offset: Int) -> Double? {
            guard offset >= 0, offset + 8 <= bytes.count else { return nil }
            var value: UInt64 = 0
            for i in 0..<8 { value |= UInt64(bytes[offset + i]) << (8 * UInt64(i)) }
            return Double(bitPattern: value)
        }
        func string(_ offset: Int, end: Int) -> String? {
            guard offset >= 0, offset < end, end <= bytes.count, let terminator = bytes[offset..<end].firstIndex(of: 0) else { return nil }
            return String(decoding: bytes[offset..<terminator], as: UTF8.self)
        }
        guard bytes.count >= 8, bytes[0..<4] == [0x63, 0x6F, 0x6F, 0x6B], let pageCount = bigEndian32(4), pageCount < 100_000 else {
            throw ImportError.unreadable("Safari’s cookies")
        }
        var pageOffset = 8 + 4 * pageCount
        var cookies: [Cookie] = []
        for page in 0..<pageCount {
            guard let pageSize = bigEndian32(8 + 4 * page), pageOffset + pageSize <= bytes.count else { break }
            let pageEnd = pageOffset + pageSize
            defer { pageOffset = pageEnd }
            guard let count = littleEndian32(pageOffset + 4), count < 100_000 else { continue }
            for index in 0..<count {
                guard let recordOffset = littleEndian32(pageOffset + 8 + 4 * index) else { break }
                let record = pageOffset + recordOffset
                guard let size = littleEndian32(record), size >= 56, record + size <= pageEnd,
                    let flags = littleEndian32(record + 8),
                    let urlOffset = littleEndian32(record + 16), let nameOffset = littleEndian32(record + 20),
                    let pathOffset = littleEndian32(record + 24), let valueOffset = littleEndian32(record + 28),
                    let expiry = double(record + 40), let creation = double(record + 48) else { continue }
                let end = record + size
                guard let host = string(record + urlOffset, end: end), let name = string(record + nameOffset, end: end),
                    let path = string(record + pathOffset, end: end), let value = string(record + valueOffset, end: end) else { continue }
                let (domain, hostOnly) = domain(host)
                cookies.append(Cookie(name: name, value: value, domain: domain, hostOnly: hostOnly, path: path.isEmpty ? "/" : path,
                    expiry: expiry > 0 ? Date(timeIntervalSinceReferenceDate: expiry) : nil,
                    creation: creation > 0 ? Date(timeIntervalSinceReferenceDate: creation) : nil,
                    secure: flags & 1 != 0, httpOnly: flags & 4 != 0, sameSite: 0))
            }
        }
        return cookies
    }

    // MARK: Passwords (LAD-21)

    // A saved sign-in, as another browser kept it. Kept in memory only, and only until the import ends.
    struct Login: Sendable {
        let origin: String
        let username: String
        let password: String
    }

    struct LoginsRead: Sendable {
        var logins: [Login] = []
        // Sign-ins for apps (android://…), and rows without a password.
        var skipped = 0
        // Passwords that couldn't be decrypted.
        var unreadable = 0
        // The sites the user told the other browser never to save passwords for, which Spinne won't offer either.
        var neverSaveOrigins: [String] = []
    }

    // Chromium's Login Data, and Login Data For Account (the passwords kept in the browser's account), decrypted with
    // the key its cookies use. The sites the user said never to save for have no password, and are left out.
    static func readChromiumLogins(from source: Source) throws -> LoginsRead {
        let files = ["Login Data", "Login Data For Account"].map { source.directory.appending(path: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        var read = LoginsRead()
        guard !files.isEmpty else { return read }
        struct Row {
            let url: String
            let username: String
            let encrypted: Data
        }
        var rows: [Row] = []
        for file in files {
            rows += try query(file, "SELECT origin_url, username_value, password_value FROM logins WHERE blacklisted_by_user = 0") { row in
                Row(url: row.text(0), username: row.text(1), encrypted: row.blob(2))
            }
        }
        var neverSave = Set<String>()
        for file in files {
            for url in try query(file, "SELECT origin_url FROM logins WHERE blacklisted_by_user = 1", { $0.text(0) }) {
                if let url = URL(string: url), let origin = PasswordStore.origin(of: url) {
                    neverSave.insert(origin)
                }
            }
        }
        read.neverSaveOrigins = neverSave.sorted()
        guard !rows.isEmpty else { return read }
        let key = try chromiumCookieKey(for: source)
        var seen = Set<String>()
        for row in rows {
            guard let url = URL(string: row.url), let origin = PasswordStore.origin(of: url) else {
                read.skipped += 1
                continue
            }
            // NB: The same sign-in can be in both files.
            guard seen.insert("\(origin) \(row.username)").inserted else { continue }
            guard !row.encrypted.isEmpty else {
                read.skipped += 1
                continue
            }
            guard let password = decryptChromiumValue(row.encrypted, key: key, stripsHostHash: false), !password.isEmpty else {
                read.unreadable += 1
                continue
            }
            read.logins.append(Login(origin: origin, username: row.username, password: password))
        }
        return read
    }

    // A passwords export: Chrome's (name,url,username,password,note), Firefox's (url,username,password,httpRealm,…)
    // and Safari's or the Passwords app's (Title,URL,Username,Password,Notes,OTPAuth), as CSV.
    static func readPasswordsCSV(_ data: Data) throws -> LoginsRead {
        guard let text = String(data: data, encoding: .utf8) else { throw ImportError.brokenPasswordFile("it isn’t text") }
        let rows = try parseCSV(text)
        guard let header = rows.first else { throw ImportError.unrecognizedPasswordFile }
        let names = header.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let urlColumn = names.firstIndex(of: "url"), let passwordColumn = names.firstIndex(of: "password") else {
            throw ImportError.unrecognizedPasswordFile
        }
        let usernameColumn = names.firstIndex(of: "username")
        var read = LoginsRead()
        for row in rows.dropFirst() {
            // NB: A blank line at the end.
            if row.count == 1, row[0].isEmpty { continue }
            func field(_ column: Int?) -> String {
                guard let column, column < row.count else { return "" }
                return row[column]
            }
            let password = field(passwordColumn)
            guard let url = URL(string: field(urlColumn)), let origin = PasswordStore.origin(of: url), !password.isEmpty else {
                read.skipped += 1
                continue
            }
            read.logins.append(Login(origin: origin, username: field(usernameColumn), password: password))
        }
        return read
    }

    // RFC 4180: fields split by commas, rows by line breaks, and a field in quotes can hold both, with "" for a quote.
    private static func parseCSV(_ text: String) throws -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var characters = text.makeIterator()
        var pending: Character? = nil
        func next() -> Character? {
            if let character = pending {
                pending = nil
                return character
            }
            return characters.next()
        }
        while let character = next() {
            if inQuotes {
                if character == "\"" {
                    if let following = next() {
                        if following == "\"" {
                            field.append("\"")
                        } else {
                            inQuotes = false
                            pending = following
                        }
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
                continue
            }
            switch character {
            case "\"":
                inQuotes = true
            case ",":
                row.append(field)
                field = ""
            case "\n", "\r\n", "\r":
                row.append(field)
                rows.append(row)
                row = []
                field = ""
            default:
                field.append(character)
            }
        }
        if inQuotes {
            // NB: The row's number only: its text holds a password.
            throw ImportError.brokenPasswordFile("row \(rows.count + 1) has a quote that never ends")
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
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
