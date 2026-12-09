/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import SwiftUI

// The welcome on first launch (LAD-59), in the style of Yab's: Spinne's own parts at their real size, pulled a little
// apart, which come together into the real window at the end. One frame that never moves: the chapter's title and one
// line at the top, Back and the dashes in one bottom corner, a quiet word and the one button in the other. Each beat
// shows before it asks. What the user picks is held, and written only at Finish.
//
// For the tester: -LadybirdSkipWelcome YES never shows it at launch, -LadybirdShowWelcome YES shows it even after it was
// finished, and -LadybirdWelcomeNeverAskDefault YES makes "Make Default" record the choice without asking macOS.
@MainActor
@Observable
final class WelcomeModel {
    static let shared = WelcomeModel()

    enum Chapter: String, CaseIterable {
        case welcome
        case everything
        case bring
        case yours
        case links
        case finish

        // How many beats the chapter shows, each waiting for a press.
        var beats: Int { self == .everything ? 4 : 1 }
    }

    struct Position: Equatable {
        var chapter: Chapter
        var beat: Int
    }

    enum PageStyle: String {
        case card
        case edge
    }

    // The window the welcome is over, while it shows.
    private(set) weak var window: WindowModel?
    private(set) var position = Position(chapter: .welcome, beat: 0)
    // The positions seen, which Back walks through, never onto one that was passed over.
    private var trail: [Position] = []
    private(set) var chapters: [Chapter] = Chapter.allCases
    private(set) var isReplay = false
    // Finish: the parts grow into the window, then the welcome goes.
    private(set) var isFinishing = false

    // Held until Finish.
    var sidebarOnRight = false
    var pageStyle = PageStyle.card
    var theme = SpaceTheme.forest
    private(set) var wantsDefaultBrowser = false

    // Bring things over.
    private(set) var sources: [BrowserImport.Source] = []
    var selectedSourceID: String? {
        didSet { countSelectedSource() }
    }
    private(set) var counts: [String: BrowserImport.Counts] = [:]
    private(set) var importStatus: String?
    // The sources this profile has brought in from the welcome, kept in Welcome.json: going back to the chapter, or a
    // replay, never brings one in twice. The import card can still bring one in again.
    private(set) var broughtIn: Set<String> = []

    var selectedSource: BrowserImport.Source? { sources.first { $0.id == selectedSourceID } ?? sources.first }

    var isShowing: Bool { window != nil }

    func isShowing(in window: WindowModel) -> Bool { self.window === window }

    // MARK: Showing

    private static var doneFile: URL? {
        LBSession.dataDirectory.map { URL(fileURLWithPath: $0).appending(path: "Welcome.json") }
    }

    // What Welcome.json keeps: when the welcome was finished or skipped, and the sources brought in from it.
    private struct Record: Codable {
        var finished: String?
        var broughtIn: [String]?
    }

    private static func readRecord() -> Record {
        guard let file = doneFile, let data = try? Data(contentsOf: file), let record = try? JSONDecoder().decode(Record.self, from: data)
        else { return Record() }
        return record
    }

    private static func writeRecord(_ record: Record) {
        guard let file = doneFile, let data = try? JSONEncoder().encode(record) else { return }
        try? data.write(to: file, options: .atomic)
    }

    private var hasBeenFinished: Bool {
        // NB: Without a profile there is nowhere to keep it, so it never shows.
        guard Self.doneFile != nil else { return true }
        return Self.readRecord().finished != nil
    }

    // The first normal window of a launch shows it, unless it was finished or skipped before.
    func windowAppeared(_ window: WindowModel) {
        guard self.window == nil, !window.isPrivate, !window.isPopup, !Self.didConsiderLaunch else { return }
        Self.didConsiderLaunch = true
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "LadybirdSkipWelcome") { return }
        guard defaults.bool(forKey: "LadybirdShowWelcome") || !hasBeenFinished else { return }
        begin(in: window, replay: false)
    }

    private static var didConsiderLaunch = false

    // From the Help menu: the welcome again, over the window in front.
    func replay(in window: WindowModel?) {
        guard let window, !window.isPrivate, !window.isPopup, !isShowing else { return }
        begin(in: window, replay: true)
    }

    private func begin(in window: WindowModel, replay: Bool) {
        isReplay = replay
        isFinishing = false
        trail = []
        position = Position(chapter: .welcome, beat: 0)
        sidebarOnRight = SidebarLayout.shared.isOnRight
        pageStyle = SidebarLayout.shared.isPageEdgeToEdge ? .edge : .card
        theme = window.activeSpace.theme
        wantsDefaultBrowser = false
        importStatus = nil
        broughtIn = Set(Self.readRecord().broughtIn ?? [])
        counts = [:]
        // NB: The welcome offers Safari only where its folder is, which can be seen without Full Disk Access; File >
        //     Import offers it always.
        sources = BrowserImport.findSources().filter { source in
            source.family != .safari || FileManager.default.fileExists(atPath: source.directory.path)
        }
        selectedSourceID = sources.first?.id
        chapters = Chapter.allCases.filter { chapter in
            switch chapter {
            case .bring: !sources.isEmpty
            case .links: !Self.isDefaultBrowser
            default: true
            }
        }
        window.closeCommandBar(focusingPage: false)
        self.window = window
        window.nsWindow?.makeFirstResponder(nil)
    }

    // MARK: Moving

    // The chapters the dashes count: all but Welcome and Finish, as in Yab's.
    var dashChapters: [Chapter] { chapters.filter { $0 != .welcome && $0 != .finish } }

    var canGoBack: Bool { !trail.isEmpty && !isFinishing }

    func forward() {
        guard !isFinishing else { return }
        trail.append(position)
        if position.beat + 1 < position.chapter.beats {
            position.beat += 1
            return
        }
        guard let index = chapters.firstIndex(of: position.chapter), index + 1 < chapters.count else { return }
        position = Position(chapter: chapters[index + 1], beat: 0)
    }

    func back() {
        guard canGoBack, let previous = trail.popLast() else { return }
        position = previous
    }

    // The main button: it does what the chapter offers, then goes on.
    func primary() {
        switch position.chapter {
        case .bring:
            bringIn()
            forward()
        case .links:
            // NB: At once, as the user pressed it: macOS asks them to confirm, which belongs with the press, not with
            //     Start Browsing two screens later.
            wantsDefaultBrowser = true
            Self.makeDefaultBrowser()
            forward()
        case .finish:
            finish()
        default:
            forward()
        }
    }

    // The quiet word: Start Fresh and Not Now go on without doing it; Skip ends the welcome, writing nothing but
    // that it was seen.
    func quiet() {
        switch position.chapter {
        case .bring:
            forward()
        case .links:
            wantsDefaultBrowser = false
            forward()
        case .finish:
            break
        default:
            end()
        }
    }

    var primaryTitle: String {
        switch position.chapter {
        case .welcome: "Get Started"
        case .bring: selectedSource.map { broughtIn.contains($0.id) } == true ? "Continue" : "Bring In"
        case .links: "Make Default"
        case .finish: "Start Browsing"
        default: "Continue"
        }
    }

    var quietTitle: String? {
        switch position.chapter {
        case .bring: "Start Fresh"
        case .links: "Not Now"
        case .finish: nil
        default: "Skip"
        }
    }

    // MARK: Finishing

    private func finish() {
        guard let window, !isFinishing else { return }
        // Written all at once, now.
        SidebarLayout.shared.isOnRight = sidebarOnRight
        SidebarLayout.shared.isPageEdgeToEdge = pageStyle == .edge
        // NB: A window keeps its Spaces in the session's store, where a new profile's window, which has no tab yet, has
        //     no place; it gets one now, so the colour is kept. A window without tabs isn't restored at launch.
        _ = window.recordedSessionWindowID()
        let space = window.activeSpace
        if space.theme != theme {
            window.updateSpace(space.id, name: space.name, icon: space.icon, theme: theme)
        }
        isFinishing = true
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : 0.7)) { [weak self] in
            self?.end()
            window.composeNewTab()
        }
    }

    private func end() {
        markFinished()
        let shown = window
        window = nil
        isFinishing = false
        if let shown, shown.commandBarTarget == nil {
            shown.focusPage()
        }
    }

    private func markFinished() {
        var record = Self.readRecord()
        record.finished = ISO8601DateFormatter().string(from: Date())
        Self.writeRecord(record)
    }

    // MARK: Bringing things over

    private func countSelectedSource() {
        guard let source = selectedSource, counts[source.id] == nil else { return }
        Task {
            let counted = await Task.detached(priority: .userInitiated) { BrowserImport.counts(for: source) }.value
            counts[source.id] = counted
        }
    }

    // Everything the browser gives without asking for a file: macOS asks for its key only now. The import goes on
    // behind the welcome.
    private func bringIn() {
        guard let source = selectedSource, let window, !broughtIn.contains(source.id) else { return }
        broughtIn.insert(source.id)
        var record = Self.readRecord()
        record.broughtIn = broughtIn.sorted()
        Self.writeRecord(record)
        importStatus = "Bringing things over from \(source.browser)…"
        let options = BrowserImporter.Options(bookmarks: true, history: true, cookies: source.family != .safari,
            passwords: source.family == .chromium)
        Task {
            let outcome = await BrowserImporter.run(from: source, options, container: window.containerOfActiveSpace) { [weak self] step in
                self?.importStatus = "Bringing things over from \(source.browser)… \(step)"
            }
            importStatus = outcome.summary
        }
    }

    // MARK: Links from other apps

    static var isDefaultBrowser: Bool {
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!),
            let identifier = Bundle(url: handler)?.bundleIdentifier, let own = Bundle.main.bundleIdentifier else { return false }
        return identifier.caseInsensitiveCompare(own) == .orderedSame
    }

    // macOS asks the user, once for each scheme.
    private static func makeDefaultBrowser() {
        if UserDefaults.standard.bool(forKey: "LadybirdWelcomeNeverAskDefault") {
            FileHandle.standardError.write(Data("Welcome: would make Spinne the default browser\n".utf8))
            return
        }
        let bundle = Bundle.main.bundleURL
        NSWorkspace.shared.setDefaultApplication(at: bundle, toOpenURLsWithScheme: "http") { error in
            guard error == nil else { return }
            NSWorkspace.shared.setDefaultApplication(at: bundle, toOpenURLsWithScheme: "https") { _ in }
        }
    }
}

// MARK: - The view

// The welcome over the whole window. Under it, the real window waits, which the parts become at Finish.
struct WelcomeOverlay: View {
    let window: WindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var keyMonitor: Any?
    // How far the beat's own motion has played: it plays on arriving, then waits.
    @State private var played = false

    private var model: WelcomeModel { .shared }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // The ground, which hides the window until Finish.
                ThemeBackground(theme: model.theme)
                    .overlay(Color.black.opacity(0.35))
                    .opacity(model.isFinishing ? 0 : 1)
                    .accessibilityHidden(true)

                if model.position.chapter == .welcome {
                    hero
                } else {
                    stage(in: geometry.size)
                }

                frame
                    .opacity(model.isFinishing ? 0 : 1)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .contentShape(Rectangle())
        .onTapGesture {}
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : .smooth(duration: 0.34), value: model.position)
        .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: model.isFinishing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome to Spinne")
        .accessibilityValue("\(model.position.chapter.rawValue):\(model.position.beat)")
        .accessibilityIdentifier("welcome")
        .onAppear {
            watchKeys()
            play()
        }
        .onDisappear(perform: stopWatchingKeys)
        .onChange(of: model.position) { _, _ in play() }
    }

    // Each beat plays its motion on arriving, then holds. With Reduce Motion it is shown at rest.
    private func play() {
        played = reduceMotion
        guard !reduceMotion else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            withAnimation(.smooth(duration: 0.6)) { played = true }
        }
    }

    // Return presses the main button; Escape and ⌘[ go back.
    private func watchKeys() {
        stopWatchingKeys()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === window.nsWindow, WelcomeModel.shared.isShowing(in: window) else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            switch (event.keyCode, modifiers) {
            case (36, []), (76, []):
                WelcomeModel.shared.primary()
                return nil
            case (53, []), (33, .command):
                WelcomeModel.shared.back()
                return nil
            default:
                return event
            }
        }
    }

    private func stopWatchingKeys() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    // MARK: Welcome

    private var hero: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
                .scaleEffect(played ? 1 : 0.9)
                .opacity(played ? 1 : 0)
                .accessibilityHidden(true)
            Text("Spinne")
                .font(.system(size: 44, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("welcome-chapter-title")
            Text("A calm, quick browser that keeps your tabs in order.")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("welcome-chapter-line")
            PrimaryButton(title: model.primaryTitle) { model.primary() }
                .padding(.top, 18)
        }
        .foregroundStyle(.white)
    }

    // MARK: The frame

    private var words: (title: String, line: String) {
        let source = model.selectedSource?.browser ?? "another browser"
        switch (model.position.chapter, model.position.beat) {
        case (.everything, 0): return ("Everything you’re used to", "Your tabs live in the sidebar. Pin the sites you use most as tiles, and keep tabs in folders.")
        case (.everything, 1): return ("Everything you’re used to", "Spaces keep work and home apart, each with its own tabs and colour.")
        case (.everything, 2): return ("Everything you’re used to", "Two pages side by side: split view, from a tab’s menu or ⌥↩ in the command bar.")
        case (.everything, _): return ("Everything you’re used to", "⌘T finds any tab, page or command, as you type.")
        case (.bring, _):
            // NB: A browser that was removed can leave its bookmarks and history behind, which can still come in.
            if let browser = model.selectedSource?.browser, BringCard.appURL(for: browser) == nil {
                return ("Bring things over", "\(browser) is no longer on this Mac, but what it held still is. Bring it in, or start fresh.")
            }
            return ("Bring things over", "Spinne found \(source) on this Mac. Bring in what it holds, or start fresh.")
        case (.yours, _): return ("Make it yours", "Where your tabs go, how the page sits, and a colour. Change any of it later.")
        case (.links, _): return ("Links from other apps", "Open the links you click in Mail, Messages and everywhere else in Spinne.")
        case (.finish, _): return ("You’re all set", model.importStatus ?? "Spinne is ready when you are.")
        case (.welcome, _): return ("Spinne", "")
        }
    }

    private var frame: some View {
        VStack(spacing: 0) {
            if model.position.chapter != .welcome {
                VStack(spacing: 8) {
                    Text(verbatim: words.title)
                        .font(.system(size: 28, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("welcome-chapter-title")
                    Text(verbatim: words.line)
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 560)
                        .accessibilityIdentifier("welcome-chapter-line")
                }
                .frame(height: 96, alignment: .top)
                .padding(.top, 48)
            }
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 12) {
                if model.position.chapter != .welcome {
                    Button { model.back() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canGoBack)
                    .opacity(model.canGoBack ? 1 : 0.35)
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("welcome-back-button")
                    Dashes()
                }
                Spacer()
                if let quiet = model.quietTitle {
                    Button(quiet) { model.quiet() }
                        .buttonStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .accessibilityIdentifier("welcome-quiet-button")
                }
                if model.position.chapter != .welcome {
                    PrimaryButton(title: model.primaryTitle) { model.primary() }
                }
            }
            .padding(20)
        }
        .foregroundStyle(.white)
    }

    // MARK: The stage

    // The window-to-be: Spinne's parts at their real size, scaled to fit and pulled apart, which close up at Finish.
    @ViewBuilder
    private func stage(in size: CGSize) -> some View {
        let finishing = model.isFinishing
        let chapter = model.position.chapter
        let scale: CGFloat = finishing ? 1 : (chapter == .yours ? 0.5 : 0.56)
        let gap: CGFloat = finishing ? 0 : 22
        let shift: CGFloat = finishing ? 0 : (chapter == .yours ? -size.width * 0.17 : 0)
        ZStack {
            WindowToBe(size: size, gap: gap, beat: model.position, played: played, sidebarOnRight: model.sidebarOnRight,
                pageStyle: model.pageStyle, theme: model.theme, showsCommandBar: chapter == .everything && model.position.beat == 3 || chapter == .finish && !finishing)
                .frame(width: size.width, height: size.height)
                .scaleEffect(scale)
                .offset(x: shift, y: finishing ? 0 : 20)
                // NB: Bring things over shows the browser's own icon and what it holds instead, and Links from other
                //     apps the apps' icons, each large on the ground, where nothing white is under them.
                .opacity((chapter == .bring || chapter == .links) && !finishing ? 0 : 1)
                .accessibilityHidden(true)
            if chapter == .yours, !finishing {
                YoursTiles()
                    .frame(width: 300)
                    .offset(x: size.width * 0.27, y: 20)
            }
            if chapter == .bring, !finishing {
                BringCard()
                    .frame(width: 420)
                    .offset(y: 20)
            }
            if chapter == .links, !finishing {
                LinksPicture()
                    .offset(y: 20)
            }
        }
    }
}

// The one button: large, with ↩ on a plate beside its words.
private struct PrimaryButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(verbatim: title)
                    .font(.system(size: 14, weight: .semibold))
                Text("↩")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .frame(width: 18, height: 18)
                    .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
            }
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier("welcome-primary-button")
    }
}

// One dash for each chapter, beside Back: done ones lit, the current one longer and filled as far as its beats have
// gone, the rest faint. Yab's numbers: 4 tall, 28 and 12 wide, 4 apart.
private struct Dashes: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        let chapters = model.dashChapters
        let current = chapters.firstIndex(of: model.position.chapter)
        HStack(spacing: 4) {
            ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                let isCurrent = index == current
                let isDone = current.map { index < $0 } ?? (model.position.chapter == .finish)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(isDone ? 0.85 : 0.22))
                    if isCurrent {
                        Capsule().fill(.white.opacity(0.85))
                            .frame(width: 28 * CGFloat(model.position.beat + 1) / CGFloat(chapter.beats))
                    }
                }
                .frame(width: isCurrent ? 28 : 12, height: 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(current.map { "\($0 + 1) of \(chapters.count)" } ?? (model.position.chapter == .finish ? "done" : ""))
        .accessibilityIdentifier("welcome-dashes")
    }
}

// MARK: - The parts

// The window as it will be: the sidebar, the page, and the ⌘T box, drawn at the window's own size.
private struct WindowToBe: View {
    let size: CGSize
    let gap: CGFloat
    let beat: WelcomeModel.Position
    let played: Bool
    let sidebarOnRight: Bool
    let pageStyle: WelcomeModel.PageStyle
    let theme: SpaceTheme
    let showsCommandBar: Bool

    private var isEverything: Bool { beat.chapter == .everything }

    var body: some View {
        let edge = pageStyle == .edge
        let inset: CGFloat = edge ? 0 : 8
        let pageWidth = size.width - 240 - inset
        let pageHeight = size.height - 2 * inset
        ZStack(alignment: .topLeading) {
            ThemeBackground(theme: shownTheme)
                .clipShape(RoundedRectangle(cornerRadius: gap > 0 ? 14 : 0, style: .continuous))
            SidebarPart(highlightsTiles: isEverything && beat.beat == 0 && played, showsSpaces: isEverything && beat.beat == 1)
                .frame(width: 240, height: size.height)
                // NB: Inside the window's edges, as the real sidebar is.
                .offset(x: sidebarOnRight ? size.width - 240 : 0)
            PagePart(splits: isEverything && beat.beat == 2 && played, cornerRadius: edge ? 0 : 10)
                .frame(width: pageWidth, height: pageHeight)
                .offset(x: sidebarOnRight ? inset : 240, y: inset)
            if showsCommandBar {
                CommandBarPart(typed: played, theme: theme)
                    .frame(width: 652)
                    .offset(x: (size.width - 652) / 2, y: size.height * 0.22 - gap * 2)
                    .opacity(played || beat.chapter == .finish ? 1 : 0)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        // NB: Nothing of the window shows outside it.
        .clipShape(RoundedRectangle(cornerRadius: gap > 0 ? 14 : 0, style: .continuous))
    }

    // Spaces: the second Space's colour, played in.
    private var shownTheme: SpaceTheme {
        isEverything && beat.beat == 1 && played ? SpaceTheme.presets[1] : theme
    }
}

private struct SidebarPart: View {
    let highlightsTiles: Bool
    let showsSpaces: Bool

    private static let tiles: [(String, Color)] = [("envelope.fill", .blue), ("calendar", .red), ("music.note", .pink), ("doc.text.fill", .orange)]
    private static let tabs = ["Weekend plans", "Recipes — Pasta", "Design review notes"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer().frame(height: 30)
            RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.12)).frame(height: 30)
            HStack(spacing: 8) {
                ForEach(Array(Self.tiles.enumerated()), id: \.offset) { _, tile in
                    Image(systemName: tile.0)
                        .font(.system(size: 15))
                        .foregroundStyle(tile.1)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.white.opacity(highlightsTiles ? 0.3 : 0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .scaleEffect(highlightsTiles ? 1.06 : 1)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                Text("Trip to Lisbon")
                Spacer()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(.white.opacity(highlightsTiles ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8))
            ForEach(Self.tabs, id: \.self) { title in
                HStack(spacing: 8) {
                    Circle().fill(.white.opacity(0.4)).frame(width: 14, height: 14)
                    Text(verbatim: title)
                    Spacer()
                }
                .font(.system(size: 13))
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(title == Self.tabs[0] ? .white.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer()
            HStack(spacing: 8) {
                ForEach(0..<3) { index in
                    Circle()
                        .fill(index == (showsSpaces ? 1 : 0) ? .white : .white.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
                Spacer()
            }
            .scaleEffect(showsSpaces ? 1.4 : 1, anchor: .leading)
            .padding(.bottom, 14)
        }
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 12)
    }
}

private struct PagePart: View {
    let splits: Bool
    let cornerRadius: CGFloat

    var body: some View {
        HStack(spacing: splits ? 8 : 0) {
            page(accent: .blue)
            if splits {
                page(accent: .orange)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
    }

    private func page(accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.75)).frame(width: 180, height: 22)
            ForEach(0..<6) { index in
                RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.1)).frame(height: 10)
                    .padding(.trailing, CGFloat(index % 3) * 60)
            }
            RoundedRectangle(cornerRadius: 8).fill(accent.opacity(0.15)).frame(height: 140)
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(white: 0.97), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// As the real bar looks in dark: its near-solid body and the chosen row in a soft grey of the Space's hue.
private struct CommandBarPart: View {
    let typed: Bool
    let theme: SpaceTheme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "plus").foregroundStyle(.secondary)
                Text(typed ? "rec" : " ")
                    .font(.system(size: 18))
                Spacer()
            }
            .padding(.horizontal, 18)
            .frame(height: 56)
            Divider()
            VStack(spacing: 4) {
                row("Recipes — Pasta", "Switch to Tab", selected: true)
                row("Reopen Closed Tab", "⇧⌘T", selected: false)
                row("recipes for dinner", "Google", selected: false)
            }
            .padding(6)
        }
        .foregroundStyle(.white)
        .background(Color(red: 0x2A / 255, green: 0x2A / 255, blue: 0x2A / 255).opacity(0.92), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.3), radius: 28, y: 12)
    }

    private func row(_ title: String, _ hint: String, selected: Bool) -> some View {
        HStack {
            Text(verbatim: title)
            Spacer()
            Text(verbatim: hint).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .font(.system(size: 14))
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(selected ? CommandBar.selectionColor(theme: theme, isDark: true) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Chapters' own parts

// Make it yours: picture tiles beside the window-to-be, which re-poses at once.
private struct YoursTiles: View {
    @Bindable private var model = WelcomeModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            group("Tabs") {
                tile("Left", id: "welcome-sidebar-left", selected: !model.sidebarOnRight) { model.sidebarOnRight = false }
                tile("Right", id: "welcome-sidebar-right", selected: model.sidebarOnRight) { model.sidebarOnRight = true }
            }
            group("Page") {
                tile("Card", id: "welcome-page-card", selected: model.pageStyle == .card) { model.pageStyle = .card }
                tile("Edge to Edge", id: "welcome-page-edge", selected: model.pageStyle == .edge) { model.pageStyle = .edge }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Colour").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 10), count: 6), alignment: .leading, spacing: 10) {
                    ForEach(SpaceTheme.presets) { preset in
                        let selected = model.theme.name == preset.name
                        Button { model.theme = preset } label: {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 30, height: 30)
                                .overlay(Circle().strokeBorder(.white, lineWidth: selected ? 2 : 0).padding(-3))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: preset.name))
                        .accessibilityValue(selected ? "selected" : "")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("welcome-space-color-\(preset.name)")
                        .help(preset.name)
                    }
                }
            }
        }
        .foregroundStyle(.white)
    }

    private func group(_ title: String, @ViewBuilder _ tiles: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 10) { tiles() }
        }
    }

    private func tile(_ title: String, id: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 130, height: 40)
                .background(.white.opacity(selected ? 0.25 : 0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(selected ? 0.8 : 0.15), lineWidth: selected ? 1.5 : 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(selected ? "selected" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

// Bring things over: the browser, what it holds counted on a card, and a choice of browser when there are more.
private struct BringCard: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        VStack(spacing: 16) {
            if let source = model.selectedSource {
                Group {
                    if let icon = Self.icon(for: source.browser) {
                        Image(nsImage: icon)
                            .resizable()
                    } else {
                        // A browser that is gone has no icon to show: its initial, on a tile the size of one.
                        Text(verbatim: String(source.browser.prefix(1)))
                            .font(.system(size: 48, weight: .semibold, design: .rounded))
                            .frame(width: 88, height: 88)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.2), lineWidth: 1))
                    }
                }
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
                let counts = model.counts[source.id]
                VStack(spacing: 0) {
                    countRow("Bookmarks", counts?.bookmarks, counted: counts != nil)
                    countRow("History", counts?.history, counted: counts != nil, unit: "pages")
                    countRow("Passwords", counts?.passwords, counted: counts != nil)
                    countRow("Sign-ins", counts?.cookieSites, counted: counts != nil, unit: "sites")
                }
                .background(Color(red: 0x2A / 255, green: 0x2A / 255, blue: 0x2A / 255).opacity(0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("welcome-import-counts")
            }
            if model.sources.count > 1 {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.sources) { source in
                            let selected = source.id == model.selectedSource?.id
                            Button { WelcomeModel.shared.selectedSourceID = source.id } label: {
                                HStack {
                                    Text(verbatim: source.name)
                                    Spacer()
                                    if selected { Image(systemName: "checkmark") }
                                }
                                .font(.system(size: 13))
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(.white.opacity(selected ? 0.18 : 0.06), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(verbatim: source.name))
                            .accessibilityValue(selected ? "selected" : "")
                            .accessibilityIdentifier("welcome-import-source-row")
                        }
                    }
                }
                .frame(maxHeight: 128)
            }
        }
        .foregroundStyle(.white)
    }

    private func countRow(_ title: String, _ count: Int?, counted: Bool, unit: String? = nil) -> some View {
        HStack {
            Text(verbatim: title)
                .foregroundStyle(.white.opacity(0.9))
            Spacer()
            Text(verbatim: !counted ? "…" : count.map { "\($0.formatted())\(unit.map { " \($0)" } ?? "")" } ?? "—")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .font(.system(size: 14))
        .padding(.horizontal, 14)
        .frame(height: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: count.map { "\($0)" } ?? (counted ? "none" : "counting")))
        .accessibilityIdentifier("welcome-import-count")
    }

    private static let bundleIDs = [
        "Chrome": "com.google.Chrome", "Arc": "company.thebrowser.Browser", "Brave": "com.brave.Browser",
        "Edge": "com.microsoft.edgemac", "Vivaldi": "com.vivaldi.Vivaldi", "Firefox": "org.mozilla.firefox",
        "Safari": "com.apple.Safari", "Chromium": "org.chromium.Chromium", "Opera": "com.operasoftware.Opera",
        "Ardia": "com.ardia.browser", "Zen": "app.zen-browser.zen",
    ]

    // Where the browser's app is, if it is still on this Mac.
    static func appURL(for browser: String) -> URL? {
        guard let id = bundleIDs.first(where: { browser.hasPrefix($0.key) })?.value else { return nil }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
    }

    static func icon(for browser: String) -> NSImage? {
        appURL(for: browser).map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
}

// Links from other apps: a link leaving a message, for the window-to-be.
// Mail's and Messages' own icons, an arrow, and Spinne's, large on the ground rather than over the window-to-be.
private struct LinksPicture: View {
    var body: some View {
        HStack(spacing: 28) {
            HStack(spacing: 16) {
                appIcon("com.apple.mail", fallback: "envelope.fill")
                appIcon("com.apple.MobileSMS", fallback: "message.fill")
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func appIcon(_ bundleID: String, fallback: String) -> some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 88, height: 88)
        } else {
            Image(systemName: fallback)
                .font(.system(size: 40))
                .foregroundStyle(.white)
                .frame(width: 88, height: 88)
                .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }
}
