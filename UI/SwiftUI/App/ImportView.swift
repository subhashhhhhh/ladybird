/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI
import UniformTypeIdentifiers

// "Import from Another Browser…" (LAD-20): a card over the window, as the bookmark editor is, to pick a browser's
// profile and what of it to bring over.
struct ImportView: View {
    let window: WindowModel
    @State private var sources: [BrowserImport.Source] = []
    @State private var selectedID: String?
    @State private var importsBookmarks = true
    @State private var importsHistory = true
    // NB: Off until the user asks: cookies are sign-ins, more sensitive than bookmarks or history (LAD-22).
    @State private var importsCookies = false
    // NB: Off until the user asks, too (LAD-21).
    @State private var importsPasswords = false
    // The passwords export the import read, which the user may want to move to the Trash: it holds every password.
    @State private var passwordsFile: URL?
    @State private var isImporting = false
    @State private var result: String?
    @State private var needsFullDiskAccess = false

    private var selected: BrowserImport.Source? { sources.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import from Another Browser").font(.headline)
            if sources.isEmpty {
                Text("No other browser’s profile was found.")
                    .foregroundStyle(.secondary)
            } else {
                // NB: Rows rather than a pop-up menu, whose menu assistive apps can't reach while the app is in the background.
                VStack(alignment: .leading, spacing: 2) {
                    Text("From").font(.subheadline.weight(.semibold))
                    ForEach(sources) { source in
                        let isSelected = source.id == selectedID
                        Button {
                            selectedID = source.id
                            result = nil
                            needsFullDiskAccess = false
                        } label: {
                            HStack {
                                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                Text(verbatim: source.name)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: source.name))
                        .accessibilityValue(isSelected ? "selected" : "")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityIdentifier("import-source-row")
                    }
                }
                Toggle("Bookmarks", isOn: $importsBookmarks)
                    .accessibilityIdentifier("import-bookmarks-toggle")
                Toggle("History", isOn: $importsHistory)
                    .accessibilityIdentifier("import-history-toggle")
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Sign-ins (cookies)", isOn: $importsCookies)
                        .accessibilityIdentifier("import-cookies-toggle")
                    if importsCookies {
                        Text(verbatim: cookiesNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("import-cookies-note")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Passwords", isOn: $importsPasswords)
                        .accessibilityIdentifier("import-passwords-toggle")
                    if importsPasswords {
                        Text(verbatim: passwordsNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("import-passwords-note")
                    }
                }
            }
            if needsFullDiskAccess {
                VStack(alignment: .leading, spacing: 6) {
                    Text("macOS keeps Safari’s bookmarks and history from other apps. To import them, turn on Spinne in Privacy & Security › Full Disk Access, then import again. You can turn it off afterwards.")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Full Disk Access Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .accessibilityIdentifier("import-full-disk-access-button")
                }
            }
            if let result {
                Text(verbatim: result)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("import-result")
            }
            if let passwordsFile {
                Button("Move \(passwordsFile.lastPathComponent) to the Trash") { trashPasswordsFile() }
                    .accessibilityIdentifier("import-csv-trash-button")
            }
            HStack {
                if isImporting {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button(result == nil ? "Cancel" : "Done") { window.isShowingImporter = false }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("import-close-button")
                Button("Import") { startImport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected == nil || isImporting || (!importsBookmarks && !importsHistory && !importsCookies && !importsPasswords))
                    .accessibilityIdentifier("import-button")
            }
        }
        .padding(20)
        .frame(width: 400)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("import-view")
        .onAppear {
            sources = BrowserImport.findSources()
            selectedID = sources.first?.id
        }
    }

    // Where the sign-ins go: the shown Space's own, if it keeps them apart, else those every other Space shares.
    private var cookiesNote: String {
        let space = window.activeSpace
        let into = space.containerID == nil ? "the sign-ins your Spaces share" : "\(space.name)’s own sign-ins"
        let asks = selected?.family == .chromium ? " macOS will ask you to let Spinne read \(selected?.browser ?? "the browser")’s key for them." : ""
        return "Keeps you signed in to most sites. They go into \(into).\(asks)"
    }

    private var passwordsNote: String {
        guard let source = selected else { return "" }
        if source.family == .chromium {
            return "macOS will ask you to let Spinne read \(source.browser)’s key for them. A password you saved in Spinne is kept over a different one."
        }
        return "First export the passwords from \(source.browser) as a CSV file. Spinne asks you for it when you import. A password you saved in Spinne is kept over a different one."
    }

    // A passwords export for a browser whose passwords Spinne can't read itself: chosen by the user, or, in a test
    // launch that reads a folder of its own, named by the launch.
    private func passwordsFileToRead(for source: BrowserImport.Source) -> URL? {
        if UserDefaults.standard.string(forKey: "LadybirdImportHome") != nil {
            return UserDefaults.standard.string(forKey: "LadybirdImportPasswordsCSV").map { URL(fileURLWithPath: $0) }
        }
        let panel = NSOpenPanel()
        panel.message = "Choose the passwords you exported from \(source.browser)."
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func trashPasswordsFile() {
        guard let file = passwordsFile else { return }
        passwordsFile = nil
        do {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
            result = [result, "Moved \(file.lastPathComponent) to the Trash."].compactMap { $0 }.joined(separator: " ")
        } catch {
            result = [result, "Couldn’t move \(file.lastPathComponent) to the Trash."].compactMap { $0 }.joined(separator: " ")
        }
    }

    private func startImport() {
        guard let source = selected else { return }
        result = nil
        needsFullDiskAccess = false
        passwordsFile = nil
        let wantsPasswords = importsPasswords
        var csvFile: URL?
        var noFileChosen = false
        if wantsPasswords, source.family != .chromium {
            csvFile = passwordsFileToRead(for: source)
            noFileChosen = csvFile == nil
        }
        isImporting = true
        let wantsBookmarks = importsBookmarks
        let wantsHistory = importsHistory
        let wantsCookies = importsCookies
        let container = window.containerOfActiveSpace
        let importedBefore = BrowserImport.lastImportedVisit(from: source)
        // NB: The files are read away from the main thread; what was read goes into our stores on it.
        Task.detached(priority: .userInitiated) {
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
            await MainActor.run { [bookmarks, visits, cookies, logins, failure] in
                finishImport(source: source, bookmarks: bookmarks, visits: visits, cookies: cookies, container: container,
                    logins: logins, csvFile: csvFile, noFileChosen: noFileChosen, failure: failure)
            }
        }
    }

    private func finishImport(source: BrowserImport.Source, bookmarks: [BrowserImport.Bookmark], visits: [BrowserImport.Visit], cookies: [BrowserImport.Cookie], container: String?,
        logins: BrowserImport.LoginsRead?, csvFile: URL?, noFileChosen: Bool, failure: Error?) {
        defer { isImporting = false }
        if let failure {
            if case BrowserImport.ImportError.needsFullDiskAccess = failure {
                needsFullDiskAccess = true
            }
            result = failure.localizedDescription
            return
        }
        var parts: [String] = []
        let bookmarkCount = bookmarks.reduce(0) { $0 + $1.bookmarkCount }
        if bookmarkCount > 0, LBImport.importBookmarksJSON(BrowserImport.json(for: bookmarks), folderTitle: "Imported from \(source.name)") {
            parts.append(bookmarkCount == 1 ? "1 bookmark" : "\(bookmarkCount.formatted()) bookmarks")
        }
        if !visits.isEmpty {
            let count = LBImport.importVisits(withURLs: visits.map(\.url), titles: visits.map(\.title), dates: visits.map(\.date))
            if let newest = visits.map(\.date).max() {
                BrowserImport.setLastImportedVisit(newest, from: source)
            }
            if count > 0 {
                parts.append(count == 1 ? "1 page of history" : "\(count.formatted()) pages of history")
            }
        }
        if !cookies.isEmpty {
            let count = LBImport.importCookies(cookies.map(Self.bridged), container: container)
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
                    passwordsFile = csvFile
                }
            } catch {
                notes.append(error.localizedDescription)
            }
        }
        let summary: String? = parts.isEmpty
            ? (notes.isEmpty ? "There was nothing to import from \(source.name)." : nil)
            : "Imported \(ListFormatter.localizedString(byJoining: parts)) from \(source.name)."
        result = ([summary].compactMap { $0 } + notes).joined(separator: " ")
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
