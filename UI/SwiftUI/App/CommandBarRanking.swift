/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import Foundation
import LadybirdBridge

// How the command bar finds and orders what it lists (LAD-58): how well a row's words match what was typed, forgiving a
// typo or two in a longer word, with an exact or a prefix match always beating a forgiven one.
enum CommandBarRanking {
    // How well each kind of match counts. Far enough apart that nothing added to a match lifts it to the next kind.
    static let exact = 1.0
    static let prefix = 0.85
    static let wordPrefix = 0.7
    static let contained = 0.5
    static let forgiven = 0.3

    // The typos a word of this many letters may have and still match: 1 at 4 to 7 letters, 2 at 8 or more, as
    // Search's bar forgives.
    static func typosAllowed(forLength length: Int) -> Int {
        switch length {
        case ..<4: 0
        case 4...7: 1
        default: 2
        }
    }

    static func words(of text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // How well the typed text matches the text of a row, nil for not at all. Every typed word must be in the row,
    // as the start of a word, inside one, or with a forgiven typo; the worst of them counts.
    static func quality(of query: String, in text: String) -> Double? {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        let lowered = text.lowercased()
        guard !query.isEmpty else { return nil }
        if lowered == query { return exact }
        if lowered.hasPrefix(query) { return prefix }
        // NB: What was typed is split only at spaces, so "a.html" must be found whole; a row's words split at any
        //     punctuation, so a typed word can be the start of one.
        let typed = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let candidates = words(of: lowered)
        guard !typed.isEmpty else { return nil }
        var worst = exact
        for word in typed {
            let best: Double
            if candidates.contains(where: { $0.hasPrefix(word) }) {
                best = wordPrefix
            } else if lowered.contains(word) {
                best = contained
            } else if candidates.contains(where: { isForgivenMatch(word, $0) }) {
                best = forgiven
            } else {
                return nil
            }
            worst = min(worst, best)
        }
        return worst
    }

    // Whether a typed word is the start of a row's word but for the typos its length allows. The first letter must be
    // right, as in Search's matcher: a typo there finds too much.
    static func isForgivenMatch(_ typed: String, _ word: String) -> Bool {
        let allowed = typosAllowed(forLength: typed.count)
        guard allowed > 0, typed.first == word.first else { return false }
        let typed = Array(typed)
        let word = Array(word)
        // The word's start, a letter or two shorter or longer than what was typed, so a dropped or added letter counts once.
        // NB: A word too short for any of those lengths can't match.
        let shortest = max(1, typed.count - allowed)
        let longest = min(word.count, typed.count + allowed)
        guard shortest <= longest else { return false }
        for length in shortest...longest {
            if editDistance(typed, Array(word[0..<length]), limit: allowed) <= allowed {
                return true
            }
        }
        return false
    }

    // Damerau-Levenshtein distance (letters added, dropped, changed or swapped with the next), stopping past the limit.
    static func editDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        if abs(a.count - b.count) > limit { return limit + 1 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var before = [Int](repeating: 0, count: b.count + 1)
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowBest = current[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    current[j] = min(current[j], before[j - 2] + 1)
                }
                rowBest = min(rowBest, current[j])
            }
            if rowBest > limit { return limit + 1 }
            (before, previous, current) = (previous, current, before)
        }
        return previous[b.count]
    }
}

// What the command bar has learned of the commands the user picks (LAD-58), as Zen's bar does: a command picked counts
// one more, up to 5, and one the bar showed but the user passed over one less, down to -5, so it sinks.
@MainActor
final class CommandLearning {
    static let shared = CommandLearning()

    private var counts: [String: Int]

    private init() {
        counts = (try? Self.file.flatMap { try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: $0)) }) ?? [:]
    }

    // A little more, or less, for each command the user has picked or passed over: never enough to lift it past a
    // better kind of match.
    func bonus(for commandID: String) -> Double {
        Double(counts[commandID] ?? 0) * 0.02
    }

    func picked(_ commandID: String, passingOver shown: [String]) {
        for id in shown where id != commandID {
            counts[id] = max((counts[id] ?? 0) - 1, -5)
        }
        counts[commandID] = min((counts[commandID] ?? 0) + 1, 5)
        counts = counts.filter { $0.value != 0 }
        save()
    }

    private func save() {
        guard let file = Self.file else {
            CommandBar.log("learning not saved: no profile folder")
            return
        }
        do {
            try JSONEncoder().encode(counts).write(to: file, options: .atomic)
            CommandBar.log("learning saved, \(counts.count) commands")
        } catch {
            CommandBar.log("learning not saved: \(error.localizedDescription)")
        }
    }

    private static var file: URL? {
        LBSession.dataDirectory.map { URL(fileURLWithPath: $0).appending(path: "CommandBarLearning.json") }
    }
}

// A site the command bar can search on its own (LAD-58): typing the start of its name offers "Search YouTube ⇥", and
// Tab makes it a chip, so what is typed next is searched for there.
struct SiteSearch: Equatable {
    let name: String
    // More names to find it by, as "yt".
    let keywords: [String]
    let host: String
    // The search's address, with %s for the words.
    let template: String

    static let all: [SiteSearch] = [
        SiteSearch(name: "YouTube", keywords: ["yt"], host: "youtube.com", template: "https://www.youtube.com/results?search_query=%s"),
        SiteSearch(name: "Wikipedia", keywords: ["wiki"], host: "wikipedia.org", template: "https://en.wikipedia.org/w/index.php?search=%s"),
        SiteSearch(name: "GitHub", keywords: ["gh"], host: "github.com", template: "https://github.com/search?q=%s"),
        SiteSearch(name: "Reddit", keywords: [], host: "reddit.com", template: "https://www.reddit.com/search/?q=%s"),
        SiteSearch(name: "Amazon", keywords: [], host: "amazon.com", template: "https://www.amazon.com/s?k=%s"),
        SiteSearch(name: "Stack Overflow", keywords: ["so"], host: "stackoverflow.com", template: "https://stackoverflow.com/search?q=%s"),
        SiteSearch(name: "MDN", keywords: ["mdn"], host: "developer.mozilla.org", template: "https://developer.mozilla.org/search?q=%s"),
        SiteSearch(name: "IMDb", keywords: [], host: "imdb.com", template: "https://www.imdb.com/find/?q=%s"),
        SiteSearch(name: "Maps", keywords: ["maps"], host: "maps.apple.com", template: "https://maps.apple.com/?q=%s"),
    ]

    // The site whose name, a keyword or its host starts with what was typed: one word of 2 letters or more.
    static func matching(_ query: String) -> SiteSearch? {
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard typed.count >= 2, !typed.contains(" ") else { return nil }
        return all.first { site in
            site.name.lowercased().hasPrefix(typed) || site.keywords.contains(typed) || site.host.hasPrefix(typed)
                || ("www." + site.host).hasPrefix(typed)
        }
    }

    func url(for words: String) -> URL? {
        guard let encoded = words.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=#?")))
        else { return nil }
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }
}
