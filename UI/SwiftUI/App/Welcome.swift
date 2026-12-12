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

    // The steps, in the order of the design (LAD-73): each spins one thread of the user's web.
    enum Chapter: String, CaseIterable {
        case welcome
        case bring
        case yours
        case spaces
        case pins
        case search
        case privacy
        case links
        case finish
        case keep

        // How many beats the chapter shows, each waiting for a press.
        var beats: Int { 1 }
    }

    // A Space as the welcome holds it until Finish: one of the window's, or a new one.
    struct SpaceDraft: Identifiable, Equatable {
        var id: String
        var name: String
        var icon: String
        var theme: SpaceTheme
        var ownSignIns: Bool
        // A Space with tabs keeps its sign-ins as they are; only an empty one can change.
        var canChangeSignIns: Bool
        var isNew: Bool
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
    var spaceDrafts: [SpaceDraft] = []
    // Pins: the sites visited most, and those picked, at most eight.
    private(set) var pinChoices: [LBHistorySite] = []
    var pickedPins: [String] = []
    static let maximumPins = 8
    var searchEngine = "Google"
    var searchSuggestions = true
    var blocksAds = true
    // When the web was spun: at Finish.
    private(set) var spunDate = Date()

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
        spaceDrafts = window.spaces.map { space in
            SpaceDraft(id: space.id, name: space.name, icon: space.icon, theme: space.theme, ownSignIns: space.keepsSitesApart,
                canChangeSignIns: window.tabs(inSpace: space.id).isEmpty, isNew: false)
        }
        pinChoices = []
        pickedPins = []
        searchEngine = LBCommandBarData.searchEngineName() ?? "Google"
        searchSuggestions = LBCommandBarData.searchSuggestionsEnabled()
        blocksAds = LBCommandBarData.contentBlockerEnabled()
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
        guard var index = chapters.firstIndex(of: position.chapter), index + 1 < chapters.count else { return }
        if chapters[index + 1] == .pins {
            loadPinChoices()
            if pinChoices.isEmpty, index + 2 < chapters.count { index += 1 }
        }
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
        case .keep:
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
        case .pins:
            pickedPins = []
            forward()
        case .keep:
            finish()
        case .finish:
            break
        default:
            end()
        }
    }

    var primaryTitle: String {
        switch position.chapter {
        case .welcome: "Begin"
        case .bring: selectedSource.map { broughtIn.contains($0.id) } == true ? "Continue" : "Bring In"
        case .links: "Make Default"
        case .pins: pickedPins.isEmpty ? "Continue" : "Pin \(pickedPins.count) Site\(pickedPins.count == 1 ? "" : "s")"
        case .keep: "Start Browsing"
        default: "Continue"
        }
    }

    var quietTitle: String? {
        switch position.chapter {
        case .bring: "Start Fresh"
        case .links, .pins, .keep: "Not Now"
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
        for draft in spaceDrafts {
            if draft.isNew {
                window.addSpace(named: draft.name, icon: draft.icon, theme: draft.theme, keepsSitesApart: draft.ownSignIns)
            } else if draft.canChangeSignIns {
                window.setKeepsSitesApart(draft.ownSignIns, forSpace: draft.id)
            }
        }
        for url in pickedPins.compactMap(URL.init(string:)) {
            if let tab = window.openNewTab(url: url, activate: false) {
                window.pin(tab)
            }
        }
        LBCommandBarData.setSearchEngineNamed(searchEngine, suggestions: searchSuggestions)
        LBCommandBarData.setContentBlockerEnabled(blocksAds)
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

    // MARK: Spaces and pins

    func addSpaceDraft() {
        var number = spaceDrafts.count + 1
        while spaceDrafts.contains(where: { $0.name == "Space \(number)" }) { number += 1 }
        let theme = SpaceTheme.next(after: spaceDrafts.map(\.theme))
        spaceDrafts.append(SpaceDraft(id: UUID().uuidString, name: "Space \(number)", icon: "", theme: theme, ownSignIns: false,
            canChangeSignIns: true, isNew: true))
    }

    func removeSpaceDraft(_ id: String) {
        spaceDrafts.removeAll { $0.id == id && $0.isNew }
    }

    private func loadPinChoices() {
        guard pinChoices.isEmpty else { return }
        pinChoices = LBCommandBarData.frequentSites(12)
        // The four visited most are picked for the user, as in the design.
        pickedPins = Array(pinChoices.prefix(4).map(\.url))
    }

    func togglePin(_ url: String) {
        if let index = pickedPins.firstIndex(of: url) {
            pickedPins.remove(at: index)
        } else if pickedPins.count < Self.maximumPins {
            pickedPins.append(url)
        }
    }

    // The threads of the user's web, as Finish and the card show them: one for each choice.
    var threads: [(symbol: String, label: String)] {
        var threads: [(String, String)] = []
        if let source = sources.first(where: { broughtIn.contains($0.id) }) {
            threads.append(("square.and.arrow.down", "Brought from \(source.browser)"))
        }
        threads.append(("sidebar.\(sidebarOnRight ? "right" : "left")", "Sidebar on the \(sidebarOnRight ? "right" : "left")"))
        for draft in spaceDrafts.prefix(4) {
            threads.append(("circle.fill", draft.name))
        }
        if !pickedPins.isEmpty {
            threads.append(("pin.fill", "\(pickedPins.count) pinned site\(pickedPins.count == 1 ? "" : "s")"))
        }
        threads.append(("magnifyingglass", searchEngine))
        if blocksAds { threads.append(("shield.lefthalf.filled", "Blocking on")) }
        if wantsDefaultBrowser || Self.isDefaultBrowser { threads.append(("link", "Links land here")) }
        return threads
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
    static func makeDefaultBrowser() {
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
                // The ground (LAD-73): lilac paper with a web across it, which hides the window until Finish.
                ZStack {
                    Spinne.paper
                    WelcomeWeb(center: model.position.chapter == .welcome
                        ? CGPoint(x: geometry.size.width / 2, y: geometry.size.height * 0.34)
                        : CGPoint(x: geometry.size.width * 0.7, y: geometry.size.height * 0.4))
                }
                .opacity(model.isFinishing ? 0 : 1)
                .accessibilityHidden(true)

                if model.position.chapter == .welcome {
                    hero(in: geometry.size)
                } else if model.isFinishing {
                    finishingStage(in: geometry.size)
                } else {
                    chapter(in: geometry.size)
                }

                frame
                    .opacity(model.isFinishing ? 0 : 1)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .contentShape(Rectangle())
        .onTapGesture {}
        .environment(\.colorScheme, .light)
        .foregroundStyle(Spinne.ink)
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

    // MARK: Arrival

    // The spider on its thread, the name large, one line, and Begin (LAD-73).
    private func hero(in size: CGSize) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Rectangle()
                    .fill(Spinne.ink)
                    .frame(width: 2, height: size.height * 0.34 - 84)
                    .offset(y: -(size.height * 0.34 - 84))
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 168, height: 168)
                    .shadow(color: Color.black.opacity(0.18), radius: 6, y: 3)
            }
            .offset(y: played ? 0 : -24)
            .opacity(played ? 1 : 0)
            .accessibilityHidden(true)
            Text("Spinne")
                .font(.system(size: 96, weight: .heavy))
                .tracking(-3)
                .padding(.top, 34)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("welcome-chapter-title")
            Text("A browser that holds what you find,\nthe way a web holds the morning dew.")
                .font(.system(size: 21))
                .foregroundStyle(Spinne.ink2)
                .multilineTextAlignment(.center)
                .lineSpacing(4)
                .padding(.top, 8)
                .accessibilityIdentifier("welcome-chapter-line")
            PrimaryButton(title: model.primaryTitle) { model.primary() }
                .padding(.top, 28)
            Text("About two minutes. Everything here can change later in Settings.")
                .font(.system(size: 14))
                .foregroundStyle(Spinne.ink2)
                .padding(.top, 22)
        }
        .padding(.top, size.height * 0.34 - 84)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) {
            HStack {
                Text("Each step spins one thread of your web.")
                Spacer()
            }
            .font(.system(size: 14))
            .foregroundStyle(Spinne.ink2)
            .padding(.horizontal, 48)
            .padding(.bottom, 30)
            .accessibilityHidden(true)
        }
    }

    // MARK: Chapters

    private var words: (title: String, line: String) {
        let source = model.selectedSource?.browser ?? "another browser"
        switch (model.position.chapter, model.position.beat) {
        case (.spaces, _): return ("Spin up\nyour Spaces", "Spaces keep work and life apart: each has its own tabs, colour and, if you like, its own sign-ins.")
        case (.pins, _): return ("Pin what you\nopen every day", "These are the sites you open most. Pinned sites sit at the top of every Space, signed in and ready.")
        case (.search, _): return ("One bar\nfor everything", "Press ⌘L or ⌘T and type: an address, a search, a tab you already have open, or a command.")
        case (.privacy, _): return ("Quiet by default", "Ads and trackers are stopped before a page loads, and each Space can keep its own sign-ins.")
        case (.keep, _): return ("Keep your web", "Every web is spun once, from what you chose. This one is yours: keep it, or share it.")
        case (.bring, _):
            // NB: A browser that was removed can leave its bookmarks and history behind, which can still come in.
            if let browser = model.selectedSource?.browser, BringCard.appURL(for: browser) == nil {
                return ("Where are you\ncoming from?", "\(browser) is no longer on this Mac, but what it held still is. Bring it in, or start fresh.")
            }
            return ("Where are you\ncoming from?", "Spinne found \(source) on this Mac. Nothing is read until you press Bring In.")
        case (.yours, _): return ("Make it yours", "Where your tabs live, how the page sits, and a colour for your Space. Change any of it later.")
        case (.links, _): return ("Catch links\nfrom everywhere", "Make Spinne your default browser, and links from Mail, Messages and every other app land here.")
        case (.finish, _): return ("Your web\nis spun", model.importStatus ?? "Every thread is something you chose. It keeps growing as you browse: new Spaces and sites add threads.")
        case (.welcome, _): return ("Spinne", "")
        }
    }

    private var chapterName: String {
        switch model.position.chapter {
        case .spaces: "Spaces"
        case .pins: "Pins"
        case .search: "Search"
        case .privacy: "Privacy"
        case .keep: "Keep"
        case .bring: "Bring"
        case .yours: "Shape"
        case .links: "Links"
        case .finish: "Spun"
        case .welcome: ""
        }
    }

    // The words and the chapter's own controls on the left; its picture on the right.
    private func chapter(in size: CGSize) -> some View {
        let columnWidth = min(512, size.width * 0.38)
        let pictureWidth = size.width - columnWidth - 80 * 2 - 60
        return HStack(alignment: .top, spacing: 60) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: words.title)
                    .font(.system(size: 52, weight: .heavy))
                    .tracking(-1.5)
                    .lineSpacing(-6)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("welcome-chapter-title")
                Text(verbatim: words.line)
                    .font(.system(size: 19))
                    .foregroundStyle(Spinne.ink2)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 16)
                    .accessibilityIdentifier("welcome-chapter-line")
                Group {
                    switch model.position.chapter {
                    case .bring: BringSources()
                    case .yours: YoursTiles()
                    case .spaces: WelcomeSpacesList()
                    case .pins: WelcomePinsPreview()
                    case .search: WelcomeSearchChoices()
                    case .privacy: WelcomePrivacyChoices()
                    case .finish: WelcomeSpunNote()
                    case .keep: WelcomeKeepActions()
                    default: EmptyView()
                    }
                }
                .padding(.top, 28)
            }
            .frame(width: columnWidth, alignment: .leading)
            picture(width: pictureWidth, height: size.height - 260)
                .frame(width: pictureWidth, height: size.height - 260)
        }
        .padding(.horizontal, 80)
        .padding(.top, 130)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func picture(width: CGFloat, height: CGFloat) -> some View {
        switch model.position.chapter {
        case .bring:
            BringCard()
        case .links:
            LinksPicture()
        case .spaces:
            WelcomeSpacesPicture()
        case .pins:
            WelcomePinsGrid()
        case .search:
            WelcomeCommandBarPicture()
        case .finish:
            WelcomeWebPicture()
        case .keep:
            WelcomeCard.Turnable()
        default:
            // The window-to-be: Spinne's parts at their real size, scaled to fit, which grow into the window at Finish.
            let full = CGSize(width: 1280, height: 800)
            let scale = min(width / full.width, height / full.height, 0.7)
            WindowToBe(size: full, gap: 22, beat: model.position, played: played, sidebarOnRight: model.sidebarOnRight,
                pageStyle: model.pageStyle, theme: model.theme)
                .overlay(alignment: .topTrailing) {
                    if model.position.chapter == .privacy { WelcomeBlockedBadge().offset(x: 20, y: -24) }
                }
                .frame(width: full.width, height: full.height)
                .scaleEffect(scale)
                .frame(width: full.width * scale, height: full.height * scale)
                .shadow(color: Color.black.opacity(0.18), radius: 4, y: 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .accessibilityHidden(true)
        }
    }

    // Finish: the window-to-be grows to the window's own size, then the welcome goes.
    private func finishingStage(in size: CGSize) -> some View {
        WindowToBe(size: size, gap: 0, beat: model.position, played: played, sidebarOnRight: model.sidebarOnRight,
            pageStyle: model.pageStyle, theme: model.theme)
            .frame(width: size.width, height: size.height)
            .accessibilityHidden(true)
    }

    // MARK: The frame

    private var frame: some View {
        VStack(spacing: 0) {
            if model.position.chapter != .welcome {
                StepPill(name: chapterName)
                    .padding(.top, 20)
            }
            Spacer(minLength: 0)
            HStack(alignment: .center, spacing: 12) {
                if model.position.chapter != .welcome {
                    Button { model.back() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .background(.white, in: Circle())
                                .overlay(Circle().strokeBorder(Spinne.rule))
                            Text("Back").font(.system(size: 17))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canGoBack)
                    .opacity(model.canGoBack ? 1 : 0.35)
                    .accessibilityLabel("Back")
                    .accessibilityIdentifier("welcome-back-button")
                }
                Spacer()
                if let quiet = model.quietTitle {
                    Button(action: { model.quiet() }) {
                        Text(verbatim: quiet)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Spinne.ink2)
                            .padding(.horizontal, 22)
                            .frame(height: 54)
                            .background(.white.opacity(0.7), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spinne.rule))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: quiet))
                    .accessibilityIdentifier("welcome-quiet-button")
                }
                if model.position.chapter != .welcome {
                    PrimaryButton(title: model.primaryTitle, isLarge: true) { model.primary() }
                }
            }
            .padding(.horizontal, 60)
            .padding(.bottom, 38)
        }
    }
}

// The step, at the top: a little web that fills in as the steps go, its name, and how far (LAD-73).
private struct StepPill: View {
    let name: String
    private var model: WelcomeModel { .shared }

    var body: some View {
        let steps = model.dashChapters + [.finish]
        let index = (steps.firstIndex(of: model.position.chapter) ?? 0) + 1
        HStack(spacing: 8) {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let spokes = 12
                let shown = max(2, spokes * index / steps.count)
                var path = Path()
                for spoke in 0..<spokes {
                    let angle = Double(spoke) / Double(spokes) * 2 * .pi - .pi / 2
                    path.move(to: center)
                    path.addLine(to: CGPoint(x: center.x + cos(angle) * size.width / 2, y: center.y + sin(angle) * size.height / 2))
                    context.stroke(path, with: .style(Spinne.ink.opacity(spoke < shown ? 0.9 : 0.25)), lineWidth: 1.4)
                    path = Path()
                }
                context.fill(Path(ellipseIn: CGRect(x: center.x - 2.5, y: center.y - 2.5, width: 5, height: 5)), with: .style(Spinne.ink))
            }
            .frame(width: 26, height: 26)
            Text(verbatim: name).font(.system(size: 16, weight: .semibold))
            + Text(verbatim: " · \(index) of \(steps.count)").font(.system(size: 16)).foregroundStyle(Spinne.ink2)
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .background(.white.opacity(0.85), in: Capsule())
        .overlay(Capsule().strokeBorder(Spinne.rule))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(model.position.chapter == .finish ? "done" : "\(index) of \(steps.count)")
        .accessibilityIdentifier("welcome-dashes")
    }
}

// The ground's web: spokes from a point and rings between them, faint, across the whole window.
private struct WelcomeWeb: View {
    let center: CGPoint

    var body: some View {
        Canvas { context, size in
            let reach = hypot(size.width, size.height)
            let spokes = 16
            var web = Path()
            for spoke in 0..<spokes {
                let angle = Double(spoke) / Double(spokes) * 2 * .pi + 0.13
                web.move(to: center)
                web.addLine(to: CGPoint(x: center.x + cos(angle) * reach, y: center.y + sin(angle) * reach))
            }
            for ring in 1...14 {
                let radius = 90 * pow(1.28, Double(ring - 1))
                for spoke in 0...spokes {
                    let angle = Double(spoke % spokes) / Double(spokes) * 2 * .pi + 0.13
                    let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
                    if spoke == 0 { web.move(to: point) } else { web.addLine(to: point) }
                }
            }
            context.stroke(web, with: .style(Spinne.ink.opacity(0.07)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

// The one button: ink, with ↩ on a plate beside its words.
private struct PrimaryButton: View {
    let title: String
    var isLarge = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text(verbatim: title)
                    .font(.system(size: isLarge ? 19 : 18, weight: .semibold))
                Text("↩")
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .frame(height: isLarge ? 54 : 52)
            .background(Spinne.brand, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier("welcome-primary-button")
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

    var body: some View {
        let edge = pageStyle == .edge
        let inset: CGFloat = edge ? 0 : 8
        let pageWidth = size.width - 240 - inset
        let pageHeight = size.height - 2 * inset
        ZStack(alignment: .topLeading) {
            ThemeBackground(theme: shownTheme)
                .clipShape(RoundedRectangle(cornerRadius: gap > 0 ? 14 : 0, style: .continuous))
            SidebarPart(highlightsTiles: false, showsSpaces: false)
                .frame(width: 240, height: size.height)
                // NB: Inside the window's edges, as the real sidebar is.
                .offset(x: sidebarOnRight ? size.width - 240 : 0)
            PagePart(splits: false, cornerRadius: edge ? 0 : 10)
                .frame(width: pageWidth, height: pageHeight)
                .offset(x: sidebarOnRight ? inset : 240, y: inset)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        // NB: Nothing of the window shows outside it.
        .clipShape(RoundedRectangle(cornerRadius: gap > 0 ? 14 : 0, style: .continuous))
    }

    // Spaces: the second Space's colour, played in.
    private var shownTheme: SpaceTheme {
        theme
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

// MARK: - Chapters' own parts

// Make it yours (LAD-73): where the sidebar goes, how the page sits, and a colour; the window-to-be re-poses at once.
private struct YoursTiles: View {
    @Bindable private var model = WelcomeModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                tile("On the left", "Like Arc", id: "welcome-sidebar-left", selected: !model.sidebarOnRight, sidebarOnRight: false) { model.sidebarOnRight = false }
                tile("On the right", "Out of the way", id: "welcome-sidebar-right", selected: model.sidebarOnRight, sidebarOnRight: true) { model.sidebarOnRight = true }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("The page").font(.system(size: 19, weight: .semibold))
                HStack(spacing: 0) {
                    segment("In a card", id: "welcome-page-card", selected: model.pageStyle == .card) { model.pageStyle = .card }
                    segment("Edge to edge", id: "welcome-page-edge", selected: model.pageStyle == .edge) { model.pageStyle = .edge }
                }
                .padding(4)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spinne.rule))
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Colour").font(.system(size: 19, weight: .semibold))
                HStack(spacing: 10) {
                    ForEach(SpaceTheme.presets) { preset in
                        let selected = model.theme.name == preset.name
                        Button { model.theme = preset } label: {
                            Circle()
                                .fill(preset.color)
                                .frame(width: 30, height: 30)
                                .overlay(Circle().strokeBorder(Spinne.brand, lineWidth: selected ? 2 : 0).padding(-4))
                                .frame(width: 38, height: 38)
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
    }

    private func tile(_ title: String, _ detail: String, id: String, selected: Bool, sidebarOnRight: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                // A little window: the sidebar in ink at its side.
                HStack(spacing: 4) {
                    if !sidebarOnRight { RoundedRectangle(cornerRadius: 3).fill(Spinne.brand).frame(width: 24) }
                    RoundedRectangle(cornerRadius: 3).fill(.white)
                    if sidebarOnRight { RoundedRectangle(cornerRadius: 3).fill(Spinne.brand).frame(width: 24) }
                }
                .padding(5)
                .frame(height: 76)
                .background(Spinne.mark.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.system(size: 16, weight: .semibold))
                    Text(verbatim: detail).font(.system(size: 14)).foregroundStyle(Spinne.ink2)
                }
            }
            .padding(14)
            .frame(width: 176, alignment: .leading)
            .background(selected ? Spinne.tint : SpinneColor.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(selected ? Spinne.brand : Spinne.rule, lineWidth: selected ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(selected ? "selected" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func segment(_ title: String, id: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 16, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? SpinneColor.white : Spinne.ink2)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(selected ? Spinne.brand : SpinneColor.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(selected ? "selected" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

// Bring things over (LAD-73): the browsers found, as cards to choose from, on the left.
private struct BringSources: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ForEach(model.sources) { source in
                    let selected = source.id == model.selectedSource?.id
                    Button { WelcomeModel.shared.selectedSourceID = source.id } label: {
                        HStack(spacing: 14) {
                            BringCard.iconView(for: source.browser, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: source.browser).font(.system(size: 17, weight: .semibold))
                                if source.name != source.browser {
                                    Text(verbatim: source.name).font(.system(size: 14)).foregroundStyle(Spinne.ink2)
                                }
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 26, height: 26)
                                    .background(Spinne.brand, in: Circle())
                            }
                        }
                        .padding(.horizontal, 18)
                        .frame(height: 70)
                        .background(selected ? Spinne.tint : SpinneColor.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? Spinne.brand : Spinne.rule, lineWidth: selected ? 1.5 : 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: source.name))
                    .accessibilityValue(selected ? "selected" : "")
                    .accessibilityIdentifier("welcome-import-source-row")
                }
            }
            .padding(1)
        }
        .frame(maxHeight: 330)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// Bring things over: the browser and Spinne, with what comes over from it, on the right.
private struct BringCard: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            if let source = model.selectedSource {
                HStack {
                    VStack(spacing: 12) {
                        Self.iconView(for: source.browser, size: 110)
                        Text(verbatim: source.browser).font(.system(size: 16)).foregroundStyle(Spinne.ink2)
                    }
                    Spacer()
                    Canvas { context, size in
                        var path = Path()
                        path.move(to: CGPoint(x: 0, y: size.height * 0.8))
                        path.addQuadCurve(to: CGPoint(x: size.width, y: size.height * 0.8), control: CGPoint(x: size.width / 2, y: -size.height * 0.4))
                        context.stroke(path, with: .style(Spinne.ink.opacity(0.5)), style: StrokeStyle(lineWidth: 1.5, dash: [2, 4]))
                    }
                    .frame(height: 60)
                    Spacer()
                    VStack(spacing: 12) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 124, height: 124)
                        Text("Spinne").font(.system(size: 16)).foregroundStyle(Spinne.ink2)
                    }
                }
                .accessibilityHidden(true)
                let counts = model.counts[source.id]
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "What comes over from \(source.browser)")
                        .font(.system(size: 19, weight: .semibold))
                        .padding(.bottom, 10)
                    countRow("bookmark.fill", "Bookmarks", counts?.bookmarks, counted: counts != nil)
                    countRow("clock.arrow.circlepath", "History", counts?.history, counted: counts != nil, unit: "pages")
                    countRow("key.fill", "Passwords", counts?.passwords, counted: counts != nil)
                    countRow("person.crop.circle", "Sign-ins", counts?.cookieSites, counted: counts != nil, unit: "sites")
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("welcome-import-counts")
            }
        }
        .frame(maxWidth: 640)
    }

    private func countRow(_ symbol: String, _ title: String, _ count: Int?, counted: Bool, unit: String? = nil) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 36, height: 36)
                .background(Spinne.tint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(verbatim: title).font(.system(size: 17, weight: .semibold))
            Spacer()
            Text(verbatim: !counted ? "…" : count.map { "\($0.formatted())\(unit.map { " \($0)" } ?? "")" } ?? "—")
                .font(.system(size: 16))
                .foregroundStyle(Spinne.ink2)
                .monospacedDigit()
        }
        .frame(height: 58)
        .overlay(alignment: .bottom) { Rectangle().fill(Spinne.rule).frame(height: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: count.map { "\($0)" } ?? (counted ? "none" : "counting")))
        .accessibilityIdentifier("welcome-import-count")
    }

    // The browser's own icon, or, for one that is gone, its initial on a tile the size of one.
    @ViewBuilder
    static func iconView(for browser: String, size: CGFloat) -> some View {
        if let icon = icon(for: browser) {
            Image(nsImage: icon).resizable().frame(width: size, height: size)
        } else {
            Text(verbatim: String(browser.prefix(1)))
                .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                .frame(width: size * 0.8, height: size * 0.8)
                .background(.white, in: RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous).strokeBorder(Spinne.rule))
                .frame(width: size, height: size)
        }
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

// Links from other apps (LAD-73): the apps' own icons down the left, each with a dotted thread to Spinne's.
private struct LinksPicture: View {
    private static let apps: [(String, String, String)] = [
        ("Mail", "com.apple.mail", "envelope.fill"), ("Messages", "com.apple.MobileSMS", "message.fill"),
        ("Calendar", "com.apple.iCal", "calendar"), ("Notes", "com.apple.Notes", "note.text"),
    ]

    var body: some View {
        GeometryReader { proxy in
            let rowHeight: CGFloat = 120
            let top = (proxy.size.height - rowHeight * CGFloat(Self.apps.count)) / 2
            let target = CGPoint(x: proxy.size.width - 180, y: proxy.size.height / 2)
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for index in Self.apps.indices {
                        var path = Path()
                        let start = CGPoint(x: 230, y: top + rowHeight * (CGFloat(index) + 0.5))
                        path.move(to: start)
                        path.addQuadCurve(to: CGPoint(x: target.x - 70, y: target.y), control: CGPoint(x: (start.x + target.x) / 2, y: start.y))
                        context.stroke(path, with: .style(Spinne.ink.opacity(0.55)), style: StrokeStyle(lineWidth: 1.5, dash: [2, 4]))
                    }
                }
                ForEach(Array(Self.apps.enumerated()), id: \.offset) { index, app in
                    HStack(spacing: 18) {
                        Text(verbatim: app.0).font(.system(size: 17)).foregroundStyle(Spinne.ink2)
                            .frame(width: 110, alignment: .trailing)
                        appIcon(app.1, fallback: app.2)
                    }
                    .offset(y: top + rowHeight * CGFloat(index) + (rowHeight - 72) / 2)
                }
                VStack(spacing: 18) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 140, height: 140)
                        .overlay(alignment: .bottomTrailing) {
                            Text("Default")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 28)
                                .background(Spinne.brand, in: Capsule())
                                .offset(x: 18, y: -6)
                        }
                    Text("macOS asks you to confirm once.").font(.system(size: 16)).foregroundStyle(Spinne.ink2)
                }
                .position(x: target.x, y: target.y + 20)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func appIcon(_ bundleID: String, fallback: String) -> some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 72, height: 72)
        } else {
            Image(systemName: fallback)
                .font(.system(size: 30))
                .foregroundStyle(Spinne.ink)
                .frame(width: 64, height: 64)
                .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .frame(width: 72, height: 72)
        }
    }
}
