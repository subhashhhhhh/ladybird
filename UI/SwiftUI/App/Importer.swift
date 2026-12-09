/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import Foundation
import LadybirdBridge

// Bringing in what another browser has (LAD-20, LAD-21, LAD-22): read away from the main thread, then put into Spinne's
// own stores on it. The import card and the welcome (LAD-59) both use it.
@MainActor
enum BrowserImporter {
    struct Options {
        var bookmarks = true
        var history = true
        var cookies = false
        var passwords = false
        // A passwords export, for a browser whose passwords Spinne can't read itself.
        var passwordsFile: URL?
        var noPasswordsFileChosen = false
    }

    struct Outcome {
        // What was brought in, in counts and sites only: never a password, nor a line of the file it came from.
        var summary: String
        var needsFullDiskAccess = false
        // The passwords export that was read, which the user may want to move to the Trash.
        var passwordsFileToOffer: URL?
        var failed = false
    }

    // How many visits are written at a time, in one transaction, before the app gets a turn (LAD-64).
    static let visitBatch = 2_000

    // progress: what is happening, as "History: N of M pages", while it goes on.
    static func run(from source: BrowserImport.Source, _ options: Options, container: String?, progress: (@MainActor (String) -> Void)? = nil) async -> Outcome {
        let wantsBookmarks = options.bookmarks
        let wantsHistory = options.history
        let wantsCookies = options.cookies
        let wantsPasswords = options.passwords
        let csvFile = options.passwordsFile
        let importedBefore = BrowserImport.lastImportedVisit(from: source)
        let read = await Task.detached(priority: .userInitiated) { () -> Read in
            var bookmarks: [BrowserImport.Bookmark] = []
            var visits: [BrowserImport.Visit] = []
            var cookies: [BrowserImport.Cookie] = []
            var logins: BrowserImport.LoginsRead?
            var failure: Error?
            do {
                if wantsBookmarks {
                    bookmarks = try BrowserImport.readBookmarks(from: source)
                }
                if wantsHistory {
                    // Only what is newer than the last import of this source, so a second import doesn't double it.
                    visits = try BrowserImport.readHistory(from: source).filter { visit in importedBefore.map { visit.date > $0 } ?? true }
                }
                if wantsCookies {
                    cookies = try BrowserImport.readCookies(from: source)
                }
                if wantsPasswords {
                    if source.family == .chromium {
                        logins = try BrowserImport.readChromiumLogins(from: source)
                    } else if let csvFile {
                        // NB: Read once, into memory, and never copied: every line of it holds a password.
                        let data: Data
                        do {
                            data = try Data(contentsOf: csvFile)
                        } catch {
                            throw BrowserImport.ImportError.unreadable("the passwords file")
                        }
                        logins = try BrowserImport.readPasswordsCSV(data)
                    }
                }
            } catch {
                failure = error
            }
            return Read(bookmarks: bookmarks, visits: visits, cookies: cookies, logins: logins, failure: failure)
        }.value
        return await finish(source: source, read, container: container, csvFile: csvFile, noFileChosen: options.noPasswordsFileChosen, progress: progress)
    }

    private struct Read: @unchecked Sendable {
        var bookmarks: [BrowserImport.Bookmark]
        var visits: [BrowserImport.Visit]
        var cookies: [BrowserImport.Cookie]
        var logins: BrowserImport.LoginsRead?
        var failure: Error?
    }

    private static func finish(source: BrowserImport.Source, _ read: Read, container: String?, csvFile: URL?, noFileChosen: Bool,
        progress: (@MainActor (String) -> Void)?) async -> Outcome {
        let bookmarks = read.bookmarks
        let visits = read.visits
        let cookies = read.cookies
        let logins = read.logins
        if let failure = read.failure {
            var outcome = Outcome(summary: failure.localizedDescription, failed: true)
            if case BrowserImport.ImportError.needsFullDiskAccess = failure {
                outcome.needsFullDiskAccess = true
            }
            return outcome
        }
        var passwordsFileToOffer: URL?
        var parts: [String] = []
        let bookmarkCount = bookmarks.reduce(0) { $0 + $1.bookmarkCount }
        if bookmarkCount > 0, LBImport.importBookmarksJSON(BrowserImport.json(for: bookmarks), folderTitle: "Imported from \(source.name)") {
            parts.append(bookmarkCount == 1 ? "1 bookmark" : "\(bookmarkCount.formatted()) bookmarks")
        }
        if !visits.isEmpty {
            // NB: In batches, each one transaction, with a turn for the app between them, so that it never freezes.
            var count = 0
            let started = Date()
            for start in stride(from: 0, to: visits.count, by: visitBatch) {
                let batch = visits[start..<min(start + visitBatch, visits.count)]
                count += LBImport.importVisits(withURLs: batch.map(\.url), titles: batch.map(\.title), dates: batch.map(\.date))
                progress?("History: \(min(start + visitBatch, visits.count).formatted()) of \(visits.count.formatted()) pages")
                await Task.yield()
            }
            BrowserController.log("imported \(count) visits in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            if let newest = visits.map(\.date).max() {
                BrowserImport.setLastImportedVisit(newest, from: source)
            }
            if count > 0 {
                parts.append(count == 1 ? "1 page of history" : "\(count.formatted()) pages of history")
            }
        }
        if !cookies.isEmpty {
            let count = LBImport.importCookies(cookies.map(bridged), container: container)
            if count > 0 {
                let sites = Set(cookies.map { $0.domain.hasPrefix("www.") ? String($0.domain.dropFirst(4)) : $0.domain }).count
                parts.append(sites == 1 ? "sign-ins for 1 site" : "sign-ins for \(sites.formatted()) sites")
            }
        }
        // NB: Only counts and sites: never a password, nor a line of the file it came from.
        var notes: [String] = []
        if noFileChosen {
            notes.append("No passwords file was chosen.")
        }
        if let logins {
            do {
                let outcome = try PasswordStore.shared.importLogins(logins.logins)
                let newNeverSave = logins.neverSaveOrigins.filter { !PasswordStore.shared.exceptions.contains($0) }
                for origin in newNeverSave {
                    PasswordStore.shared.addException(origin)
                }
                if !newNeverSave.isEmpty {
                    notes.append(newNeverSave.count == 1
                        ? "Spinne won’t offer to save passwords for 1 site that \(source.browser) never saved them for."
                        : "Spinne won’t offer to save passwords for \(newNeverSave.count.formatted()) sites that \(source.browser) never saved them for.")
                }
                if outcome.added > 0 {
                    parts.append(outcome.added == 1 ? "1 password" : "\(outcome.added.formatted()) passwords")
                }
                if outcome.kept > 0 {
                    let sites = ListFormatter.localizedString(byJoining: outcome.keptSites)
                    notes.append(outcome.kept == 1
                        ? "Kept 1 password saved in Spinne that differs, for \(sites)."
                        : "Kept \(outcome.kept.formatted()) passwords saved in Spinne that differ, for \(sites).")
                }
                let skipped = logins.skipped + outcome.skipped
                if skipped > 0 {
                    notes.append(skipped == 1
                        ? "Skipped 1 sign-in that was for an app, or had no password or no user name."
                        : "Skipped \(skipped.formatted()) sign-ins that were for apps, or had no password or no user name.")
                }
                if logins.unreadable > 0 {
                    notes.append(logins.unreadable == 1 ? "1 password couldn’t be decrypted." : "\(logins.unreadable.formatted()) passwords couldn’t be decrypted.")
                }
                if outcome.added + outcome.unchanged + outcome.kept > 0, let csvFile {
                    passwordsFileToOffer = csvFile
                }
            } catch {
                notes.append(error.localizedDescription)
            }
        }
        let summary: String? = parts.isEmpty
            ? (notes.isEmpty ? "There was nothing to import from \(source.name)." : nil)
            : "Imported \(ListFormatter.localizedString(byJoining: parts)) from \(source.name)."
        return Outcome(summary: ([summary].compactMap { $0 } + notes).joined(separator: " "), passwordsFileToOffer: passwordsFileToOffer)
    }


    private static func bridged(_ cookie: BrowserImport.Cookie) -> LBImportedCookie {
        let bridged = LBImportedCookie()
        bridged.name = cookie.name
        bridged.value = cookie.value
        bridged.domain = cookie.domain
        bridged.path = cookie.path
        bridged.expiry = cookie.expiry
        bridged.creation = cookie.creation
        bridged.secure = cookie.secure
        bridged.httpOnly = cookie.httpOnly
        bridged.hostOnly = cookie.hostOnly
        bridged.sameSite = cookie.sameSite
        return bridged
    }
}
