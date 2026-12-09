/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import Foundation
import Observation

// "Always open this site in…" (LAD-27), as Arc's Air Traffic Control: a site, with every subdomain of it, opens in a
// Space of the user's choosing when it comes from another app or is typed into a new tab. A page's own pop-ups and
// links stay where the page is, as they must stay in its container (LAD-26).
//
// A Space is named by its container if it keeps its sites apart, which never changes, and else by its name, as its ID
// changes when a closed window comes back.
@Observable
@MainActor
final class SiteRules {
    static let shared = SiteRules()

    private(set) var rules: [SidebarStore.SiteRuleRecord]

    private init() {
        rules = SidebarStore.shared.siteRules
    }

    // The site a rule is for, from an address: its host, without "www.". Nil for what has no host, as about: pages.
    static func site(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            var host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        return host
    }

    // The site of what the user typed, when it is an address: with or without its scheme. Nil for words to search for.
    static func site(ofUserInput input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        if let url = URL(string: trimmed), url.scheme != nil, let site = site(of: url) {
            return site
        }
        guard trimmed.contains("."), let url = URL(string: "https://" + trimmed) else { return nil }
        return site(of: url)
    }

    // The rule for an address: the one for its own site, or else for the nearest site it is a subdomain of.
    func rule(for site: String) -> SidebarStore.SiteRuleRecord? {
        rules.filter { site == $0.site || site.hasSuffix("." + $0.site) }.max { $0.site.count < $1.site.count }
    }

    func rule(for url: URL) -> SidebarStore.SiteRuleRecord? {
        Self.site(of: url).flatMap { rule(for: $0) }
    }

    func rules(for space: Space) -> [SidebarStore.SiteRuleRecord] {
        rules.filter { Self.rule($0, names: space) }.sorted { $0.site < $1.site }
    }

    static func rule(_ rule: SidebarStore.SiteRuleRecord, names space: Space) -> Bool {
        if let container = rule.container {
            return space.containerID == container
        }
        return space.containerID == nil && space.name.compare(rule.spaceName, options: .caseInsensitive) == .orderedSame
    }

    // The site opens in the Space from now on, rather than where its rule said before, if it had one.
    func setSpace(_ space: Space, for site: String) {
        let site = site.lowercased()
        rules.removeAll { $0.site == site }
        rules.append(.init(site: site, spaceName: space.name, container: space.containerID))
        save()
    }

    func remove(site: String) {
        rules.removeAll { $0.site == site }
        save()
    }

    // A Space's rules follow it when it's renamed: a Space of no container is known by its name.
    func spaceRenamed(from oldName: String, to space: Space) {
        guard space.containerID == nil else { return }
        var changed = false
        for index in rules.indices where rules[index].container == nil && rules[index].spaceName.compare(oldName, options: .caseInsensitive) == .orderedSame {
            rules[index].spaceName = space.name
            changed = true
        }
        if changed {
            save()
        }
    }

    // The Space is gone, and its rules with it.
    func spaceDeleted(_ space: Space) {
        let count = rules.count
        rules.removeAll { Self.rule($0, names: space) }
        if rules.count != count {
            save()
        }
    }

    private func save() {
        SidebarStore.shared.siteRules = rules
    }
}
