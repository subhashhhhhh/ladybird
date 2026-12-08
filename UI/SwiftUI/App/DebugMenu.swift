/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// The Debug menu (LAD-45), as the Qt frontend's: dumps of the page's insides to the log, overlays that show how the
// engine lays out and paints, the tab performance monitor, crashing parts of the engine, and pretending to be another
// browser. It shows only while the advanced debug menu setting is on, as there.
@MainActor
@Observable
final class DebugModel {
    static let shared = DebugModel()

    private(set) var isShown = false
    private(set) var showsTabPerformanceMonitor = false
    // NB: The engine doesn't say what these start as; these are its defaults.
    var showsLineBoxBorders = false { didSet { LBDebugMenu.setShowsLineBoxBorders(showsLineBoxBorders) } }
    var showsCaretHitTestOverlay = false { didSet { LBDebugMenu.setShowsCaretHitTestOverlay(showsCaretHitTestOverlay) } }
    var showsCompositorLayers = false { didSet { LBDebugMenu.setShowsCompositorLayers(showsCompositorLayers) } }
    var scriptingEnabled = true { didSet { LBDebugMenu.setScriptingEnabled(scriptingEnabled) } }
    var blocksPopUps = true { didSet { LBDebugMenu.setBlocksPopUps(blocksPopUps) } }
    var userAgentName: String? { didSet { LBDebugMenu.setUserAgentNamed(userAgentName) } }
    var navigatorCompatibilityMode = 0 { didSet { LBDebugMenu.setNavigatorCompatibilityMode(navigatorCompatibilityMode) } }

    private init() {
        refresh()
        LBDebugMenu.onSettingsChange = {
            MainActor.assumeIsolated { DebugModel.shared.refresh() }
        }
    }

    func refresh() {
        isShown = LBDebugMenu.isShown
        showsTabPerformanceMonitor = LBDebugMenu.showsTabPerformanceMonitor
    }

    func setShowsTabPerformanceMonitor(_ shows: Bool) {
        LBDebugMenu.showsTabPerformanceMonitor = shows
        showsTabPerformanceMonitor = shows
    }
}

struct DebugCommands: Commands {
    @FocusedValue(\.browserWindow) private var window
    private var model: DebugModel { DebugModel.shared }

    private var tab: LBTab? { window?.selectedTab?.bridgeTab }

    var body: some Commands {
        if model.isShown {
            CommandMenu("Debug") {
                Menu("Dump") {
                    request("Session History Tree", "dump-session-history")
                    request("DOM Tree", "dump-dom-tree")
                    request("Layout Tree", "dump-layout-tree")
                    request("Stacking Context Tree", "dump-stacking-context-tree")
                    request("Site Isolation Process Tree", "dump-site-isolation-process-tree")
                    request("Display List", "dump-display-list")
                    request("Style Sheets", "dump-style-sheets")
                    request("All Resolved Styles", "dump-all-resolved-styles")
                    request("CSS Errors", "dump-all-css-errors")
                    Button("Cookies") { LBDebugMenu.dumpCookies() }
                    request("Local Storage", "dump-local-storage")
                    request("Session Storage", "dump-session-storage")
                    Button("GC Graph") { tab?.dumpGCGraph() }
                        .disabled(tab == nil)
                }
                Divider()
                Toggle("Show Line Box Borders", isOn: Bindable(model).showsLineBoxBorders)
                Toggle("Show Caret Hit Test Debug Overlay", isOn: Bindable(model).showsCaretHitTestOverlay)
                Toggle("Show Compositor Layers and Tiles", isOn: Bindable(model).showsCompositorLayers)
                Toggle("Show Tab Performance Monitor", isOn: Binding(get: { model.showsTabPerformanceMonitor }, set: { model.setShowsTabPerformanceMonitor($0) }))
                Divider()
                request("Report Leaked Documents", "report-leaked-documents")
                request("Collect Garbage", "collect-garbage")
                request("Crash Current Page", "crash-current-page")
                Button("Crash Compositor Process") { LBDebugMenu.crashCompositorProcess() }
                Divider()
                Picker("Spoof User Agent", selection: Bindable(model).userAgentName) {
                    Text("Disabled").tag(String?.none)
                    ForEach(LBDebugMenu.userAgentNames, id: \.self) { name in
                        Text(name).tag(String?.some(name))
                    }
                }
                Picker("Navigator Compatibility Mode", selection: Bindable(model).navigatorCompatibilityMode) {
                    Text("Chrome").tag(0)
                    Text("Gecko").tag(1)
                    Text("WebKit").tag(2)
                }
                Divider()
                Toggle("Enable Scripting", isOn: Bindable(model).scriptingEnabled)
                Toggle("Block Pop-ups", isOn: Bindable(model).blocksPopUps)
            }
        }
    }

    private func request(_ title: String, _ request: String) -> some View {
        Button(title) { tab?.debugRequest(request) }
            .disabled(tab == nil)
    }
}

// The tab performance monitor: the tab's CPU, memory, network and frame rate, as the Qt frontend's
// PerformanceMonitorWidget shows them.
struct PerformanceMonitor: View {
    let text: String
    let note: String?

    var body: some View {
        HStack {
            Text(verbatim: text)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(.bar)
        .help(note ?? "")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(note.map { "\(text) \($0)" } ?? text)
        .accessibilityIdentifier("performance-monitor")
    }
}
