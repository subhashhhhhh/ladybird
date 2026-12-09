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
                    .disabled(selected == nil || isImporting || (!importsBookmarks && !importsHistory))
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

    private func startImport() {
        guard let source = selected else { return }
        isImporting = true
        result = nil
        needsFullDiskAccess = false
        let wantsBookmarks = importsBookmarks
        let wantsHistory = importsHistory
        let importedBefore = BrowserImport.lastImportedVisit(from: source)
        // NB: The files are read away from the main thread; what was read goes into our stores on it.
        Task.detached(priority: .userInitiated) {
            var bookmarks: [BrowserImport.Bookmark] = []
            var visits: [BrowserImport.Visit] = []
            var failure: Error?
            do {
                if wantsBookmarks {
                    bookmarks = try BrowserImport.readBookmarks(from: source)
                }
                if wantsHistory {
                    // Only what is newer than the last import of this source, so a second import doesn't double it.
                    visits = try BrowserImport.readHistory(from: source).filter { visit in importedBefore.map { visit.date > $0 } ?? true }
                }
            } catch {
                failure = error
            }
            await MainActor.run { [bookmarks, visits, failure] in
                finishImport(source: source, bookmarks: bookmarks, visits: visits, failure: failure)
            }
        }
    }

    private func finishImport(source: BrowserImport.Source, bookmarks: [BrowserImport.Bookmark], visits: [BrowserImport.Visit], failure: Error?) {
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
        result = parts.isEmpty ? "There was nothing to import from \(source.name)." : "Imported \(parts.joined(separator: " and ")) from \(source.name)."
    }
}
