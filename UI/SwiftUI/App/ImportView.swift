/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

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
                    .disabled(selected == nil || isImporting || (!importsBookmarks && !importsHistory && !importsCookies))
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

    private func startImport() {
        guard let source = selected else { return }
        isImporting = true
        result = nil
        needsFullDiskAccess = false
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
            } catch {
                failure = error
            }
            await MainActor.run { [bookmarks, visits, cookies, failure] in
                finishImport(source: source, bookmarks: bookmarks, visits: visits, cookies: cookies, container: container, failure: failure)
            }
        }
    }

    private func finishImport(source: BrowserImport.Source, bookmarks: [BrowserImport.Bookmark], visits: [BrowserImport.Visit], cookies: [BrowserImport.Cookie], container: String?, failure: Error?) {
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
        result = parts.isEmpty ? "There was nothing to import from \(source.name)." : "Imported \(ListFormatter.localizedString(byJoining: parts)) from \(source.name)."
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
