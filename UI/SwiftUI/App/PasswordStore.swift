/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import Foundation
import LadybirdBridge
import Observation
import Security

// The passwords the user saved (LAD-56), in the macOS Keychain: generic passwords under the app's own service, so the
// installed Spinne and a development build never share them. Each item's account is "<origin> <user name>", its label
// the site, its data the password. Every Space shares them, as sign-in data the user chose to keep; a page only ever
// gets those of its own origin.
@MainActor
@Observable
final class PasswordStore {
    static let shared = PasswordStore()

    struct Account: Identifiable, Hashable {
        let origin: String
        let username: String
        var id: String { "\(origin) \(username)" }
        var site: String { PasswordStore.site(ofOrigin: origin) }
    }

    private(set) var accounts: [Account] = []
    // Origins the user said never to offer saving for, kept in the profile; they are not secret.
    private(set) var exceptions: [String] = []

    static let service = Bundle.main.bundleIdentifier == installedBundleID ? "Spinne Passwords" : "Spinne Passwords (Development)"
    private static let installedBundleID = "org.spinne.Spinne"
    static let testKeychainPassword = "spinne-test-keychain"

    // A keychain file of the tests' own, in place of the login keychain, when the launch asks for one in its profile.
    // NB: Opened at launch (see LadybirdApp), so a launch that asks for one wrongly says so at once.
    static let testKeychain: SecKeychain? = openTestKeychain()
    private var testKeychain: SecKeychain? { Self.testKeychain }
    var isUsingTestKeychain: Bool { testKeychain != nil }

    private init() {
        reload()
        loadExceptions()
    }

    // MARK: Origins

    // The origin of a page, as the store keys passwords by: scheme, host and a port other than the scheme's own.
    nonisolated static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        let defaultPort = scheme == "https" ? 443 : 80
        if let port = url.port, port != defaultPort {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    nonisolated static func site(ofOrigin origin: String) -> String {
        let host = URL(string: origin)?.host() ?? origin
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: Reading

    func accounts(forOrigin origin: String) -> [Account] {
        accounts.filter { $0.origin == origin }
    }

    func password(for account: Account) -> String? {
        var query = baseQuery(account: account.id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // NB: Only the attributes: no password leaves the keychain to list them.
    func reload() {
        var query = baseQuery(account: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else {
            accounts = []
            return
        }
        accounts = items.compactMap { item in
            guard let key = item[kSecAttrAccount as String] as? String, let space = key.firstIndex(of: " ") else { return nil }
            return Account(origin: String(key[..<space]), username: String(key[key.index(after: space)...]))
        }
        .sorted { ($0.site, $0.username) < ($1.site, $1.username) }
    }

    // MARK: Writing

    @discardableResult
    func save(origin: String, username: String, password: String) -> Bool {
        let account = Account(origin: origin, username: username)
        let data = Data(password.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery(account: account.id) as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery(account: account.id, forAdding: true)
            add[kSecAttrLabel as String] = "\(account.site) (\(Self.service))"
            add[kSecValueData as String] = data
            status = SecItemAdd(add as CFDictionary, nil)
        }
        reload()
        return status == errSecSuccess
    }

    func delete(_ account: Account) {
        SecItemDelete(baseQuery(account: account.id) as CFDictionary)
        reload()
    }

    // MARK: Importing (LAD-21)

    struct ImportOutcome {
        var added = 0
        var unchanged = 0
        // Saved here already with another password: the one saved here is kept, as it is likely the newer.
        var kept = 0
        var keptSites: [String] = []
        // Without a user name, for a site that has a sign-in with one.
        var skipped = 0
    }

    enum ImportRefusal: LocalizedError {
        case testWithoutTestKeychain
        var errorDescription: String? {
            "Passwords aren’t imported in a test launch without -LadybirdTestKeychain, so that no test writes into the login keychain."
        }
    }

    func importLogins(_ logins: [BrowserImport.Login]) throws -> ImportOutcome {
        // NB: A launch that reads another browser's files from a folder of its own is a test, and a test never writes
        //     into the login keychain.
        if UserDefaults.standard.string(forKey: "LadybirdImportHome") != nil, !isUsingTestKeychain {
            throw ImportRefusal.testWithoutTestKeychain
        }
        var outcome = ImportOutcome()
        var keptSites = Set<String>()
        for login in logins {
            let saved = accounts(forOrigin: login.origin)
            if login.username.isEmpty, saved.contains(where: { !$0.username.isEmpty }) {
                outcome.skipped += 1
                continue
            }
            if let existing = saved.first(where: { $0.username == login.username }) {
                if password(for: existing) == login.password {
                    outcome.unchanged += 1
                } else {
                    outcome.kept += 1
                    keptSites.insert(existing.site)
                }
                continue
            }
            if save(origin: login.origin, username: login.username, password: login.password) {
                outcome.added += 1
            }
        }
        outcome.keptSites = keptSites.sorted()
        return outcome
    }

    // MARK: Never for this site

    func addException(_ origin: String) {
        guard !exceptions.contains(origin) else { return }
        exceptions.append(origin)
        exceptions.sort()
        saveExceptions()
    }

    func removeException(_ origin: String) {
        exceptions.removeAll { $0 == origin }
        saveExceptions()
    }

    private var exceptionsFile: URL? {
        LBSession.dataDirectory.map { URL(fileURLWithPath: $0).appending(path: "PasswordExceptions.json") }
    }

    private func loadExceptions() {
        guard let file = exceptionsFile, let data = try? Data(contentsOf: file), let origins = try? JSONDecoder().decode([String].self, from: data) else { return }
        exceptions = origins.sorted()
    }

    private func saveExceptions() {
        guard let file = exceptionsFile, let data = try? JSONEncoder().encode(exceptions) else { return }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Keychain

    private func baseQuery(account: String?, forAdding: Bool = false) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
        ]
        if let account {
            query[kSecAttrAccount as String] = account
        }
        if let testKeychain {
            if forAdding {
                query[kSecUseKeychain as String] = testKeychain
            } else {
                query[kSecMatchSearchList as String] = [testKeychain]
            }
        }
        return query
    }

    // `-LadybirdTestKeychain <path>`, only for a development build launched with --profile-path, and only for a path
    // inside that profile. Anything else uses the login keychain, under the bundle's own service.
    private static func openTestKeychain() -> SecKeychain? {
        guard let requested = UserDefaults.standard.string(forKey: "LadybirdTestKeychain") else { return nil }
        func refuse(_ reason: String) -> SecKeychain? {
            FileHandle.standardError.write(Data("Ignoring -LadybirdTestKeychain: \(reason)\n".utf8))
            return nil
        }
        guard Bundle.main.bundleIdentifier != installedBundleID else { return refuse("not in the installed app") }
        guard let profile = profilePathArgument() else { return refuse("there is no --profile-path") }
        let profileURL = URL(fileURLWithPath: profile).resolvingSymlinksInPath().standardizedFileURL
        let keychainURL = URL(fileURLWithPath: requested)
        // NB: The folder is resolved, as the file need not exist yet.
        let resolved = keychainURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.appending(path: keychainURL.lastPathComponent)
        guard resolved.path.hasPrefix(profileURL.path + "/") else { return refuse("it is not inside the profile") }

        var keychain: SecKeychain?
        let password = testKeychainPassword
        if FileManager.default.fileExists(atPath: resolved.path) {
            guard SecKeychainOpen(resolved.path, &keychain) == errSecSuccess, let keychain else { return refuse("it can't be opened") }
            // NB: Unlocked here with its own password, so that nothing ever asks the user to.
            guard SecKeychainUnlock(keychain, UInt32(password.utf8.count), password, true) == errSecSuccess else { return refuse("it can't be unlocked") }
        } else {
            guard SecKeychainCreate(resolved.path, UInt32(password.utf8.count), password, false, nil, &keychain) == errSecSuccess, let keychain else {
                return refuse("it can't be created")
            }
            var settings = SecKeychainSettings(version: UInt32(SEC_KEYCHAIN_SETTINGS_VERS1), lockOnSleep: false, useLockInterval: false, lockInterval: UInt32(INT_MAX))
            SecKeychainSetSettings(keychain, &settings)
        }
        return keychain
    }

    private static func profilePathArgument() -> String? {
        let arguments = CommandLine.arguments
        for (index, argument) in arguments.enumerated() {
            if argument == "--profile-path", index + 1 < arguments.count {
                return arguments[index + 1]
            }
            if argument.hasPrefix("--profile-path=") {
                return String(argument.dropFirst("--profile-path=".count))
            }
        }
        return nil
    }
}
