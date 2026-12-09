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
        let options = BrowserImporter.Options(bookmarks: importsBookmarks, history: importsHistory, cookies: importsCookies,
            passwords: wantsPasswords, passwordsFile: csvFile, noPasswordsFileChosen: noFileChosen)
        Task {
            let outcome = await BrowserImporter.run(from: source, options, container: window.containerOfActiveSpace) { step in
                result = step
            }
            isImporting = false
            needsFullDiskAccess = outcome.needsFullDiskAccess
            passwordsFile = outcome.passwordsFileToOffer
            result = outcome.summary
        }
    }
}
