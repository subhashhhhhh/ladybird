/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LocalAuthentication
import SwiftUI

// MARK: Offer to save

// After a sign-in that worked (LAD-56): the offer to save its password, or to update the one saved for that account.
struct PasswordSaveCard: View {
    let tab: TabModel
    let offer: TabModel.PasswordOffer

    private var question: String {
        offer.isUpdate ? "Update password for \(offer.site)?" : "Save password for \(offer.site)?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "key.fill").foregroundStyle(.secondary)
                Text(verbatim: question).font(.headline)
            }
            if !offer.username.isEmpty {
                Text(verbatim: offer.username)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Never for This Site") { tab.neverSavePasswords() }
                    .accessibilityIdentifier("password-never-button")
                Spacer()
                Button("Not Now") { tab.dismissPasswordOffer() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("password-not-now-button")
                Button(offer.isUpdate ? "Update" : "Save") { tab.savePasswordOffer() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("password-save-button")
            }
        }
        .padding(14)
        .frame(width: 340)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(radius: 8, y: 2)
        .padding(12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: question))
        .accessibilityIdentifier("password-save-bar")
    }
}

// MARK: Fill

// The saved accounts for the sign-in field the user reached, under it. Nothing is filled until the user picks one.
struct PasswordFillMenu: View {
    let tab: TabModel
    let fill: TabModel.PasswordFill

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(fill.accounts) { account in
                Button {
                    tab.fill(with: account)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: account.username.isEmpty ? "No user name" : account.username)
                            Text(verbatim: account.site).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: account.username))
                .accessibilityIdentifier("password-fill-row")
            }
            Divider()
            Button("Close") { tab.dismissPasswordFill() }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .accessibilityIdentifier("password-fill-close-button")
        }
        .frame(width: max(220, min(fill.fieldRect.width, 360)), alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(radius: 6, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("password-fill-menu")
        .onExitCommand { tab.dismissPasswordFill() }
        .accessibilityAction(.escape) { tab.dismissPasswordFill() }
    }
}

// MARK: Passwords window

// Spinne › Passwords…: every saved password, to find, show, copy and delete, and the sites never to offer saving for.
// Showing or copying a password asks for Touch ID or the Mac's password first, once while the window is open.
struct PasswordsView: View {
    @State private var store = PasswordStore.shared
    @State private var query = ""
    @State private var revealed: [String: String] = [:]
    @State private var isAuthenticated = false
    @State private var pendingDelete: PasswordStore.Account?
    @State private var message: String?

    private var filtered: [PasswordStore.Account] {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return store.accounts }
        return store.accounts.filter { $0.site.lowercased().contains(query) || $0.username.lowercased().contains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("passwords-search-field")
            List {
                Section("Passwords") {
                    if filtered.isEmpty {
                        Text(store.accounts.isEmpty ? "No saved passwords." : "No passwords match.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(filtered) { account in
                        row(account)
                    }
                }
                if !store.exceptions.isEmpty {
                    Section("Never Saved") {
                        ForEach(store.exceptions, id: \.self) { origin in
                            HStack {
                                Text(verbatim: PasswordStore.site(ofOrigin: origin))
                                Spacer()
                                Button("Remove") { store.removeException(origin) }
                                    .accessibilityIdentifier("password-exception-remove-button")
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(Text(verbatim: PasswordStore.site(ofOrigin: origin)))
                            .accessibilityIdentifier("password-exception-row")
                        }
                    }
                }
            }
            if let message {
                Text(verbatim: message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(minWidth: 520, minHeight: 380)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("passwords-view")
        .onAppear { store.reload() }
        .onDisappear {
            // NB: Shown passwords don't outlive the window.
            revealed = [:]
            isAuthenticated = false
        }
        .alert(deleteTitle, isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let account = pendingDelete {
                    revealed[account.id] = nil
                    store.delete(account)
                }
                pendingDelete = nil
            }
            .accessibilityIdentifier("password-delete-confirm-button")
            Button("Cancel", role: .cancel) { pendingDelete = nil }
                .accessibilityIdentifier("password-delete-cancel-button")
        }
    }

    private var deleteTitle: String {
        guard let account = pendingDelete else { return "" }
        return "Delete the password for \(account.site) — \(account.username)?"
    }

    private func row(_ account: PasswordStore.Account) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: account.site)
                Text(verbatim: account.username.isEmpty ? "No user name" : account.username)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(verbatim: revealed[account.id] ?? "••••••••")
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .accessibilityIdentifier("password-value")
            Button(revealed[account.id] == nil ? "Show" : "Hide") {
                if revealed[account.id] != nil {
                    revealed[account.id] = nil
                } else {
                    authenticate(for: account) { revealed[account.id] = store.password(for: account) }
                }
            }
            .accessibilityIdentifier("password-reveal-button")
            Button("Copy") {
                authenticate(for: account) {
                    guard let password = store.password(for: account) else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(password, forType: .string)
                    message = "Copied the password for \(account.site)."
                }
            }
            .accessibilityIdentifier("password-copy-button")
            Button("Delete") { pendingDelete = account }
                .accessibilityIdentifier("password-delete-button")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "\(account.site) — \(account.username)"))
        .accessibilityIdentifier("password-row")
    }

    // Touch ID, or the Mac's password, before a password leaves the keychain for the screen or the clipboard. The
    // tests' own keychain needs none, as it holds only their passwords.
    private func authenticate(for account: PasswordStore.Account, then action: @escaping () -> Void) {
        if isAuthenticated || store.isUsingTestKeychain {
            action()
            return
        }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            message = "This Mac can't confirm it's you, so passwords can't be shown."
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "show the password for \(account.site)") { success, _ in
            Task { @MainActor in
                if success {
                    isAuthenticated = true
                    action()
                }
            }
        }
    }
}
