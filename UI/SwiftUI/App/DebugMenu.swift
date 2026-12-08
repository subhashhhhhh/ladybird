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
    @Environment(\.openWindow) private var openWindow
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
                // NB: As in the Qt frontend, the window that lists the layers opens with them.
                Toggle("Show Compositor Layers and Tiles", isOn: Binding(get: { model.showsCompositorLayers }, set: { shows in
                    model.showsCompositorLayers = shows
                    if shows { openWindow(id: "compositor-layers") }
                }))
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

// The compositor's layers for the tab the user is in (LAD-45), as the Qt frontend's CompositorLayersWindow lists them:
// each with a check to show it, selected ones showing their tiles over the page, and what made them.
struct CompositorLayersView: View {
    @State private var layers: LBCompositorLayers?
    @State private var tab: TabModel?
    @State private var selection = Set<UInt64>()
    @State private var lastClicked: UInt64?
    @State private var sortOrder = [KeyPathComparator(\LBCompositorLayer.position, order: .reverse)]

    private let timer = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()

    private var bridgeTab: LBTab? { tab?.bridgeTab }

    private var rows: [LBCompositorLayer] {
        (layers?.layers ?? []).sorted(using: sortOrder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Show Only Selected") { bridgeTab?.showOnlyCompositorLayers(selection.map { NSNumber(value: $0) }) }
                    .disabled(selection.isEmpty)
                    .help("Uncheck every layer but the selected ones.")
                Button("Show All") { bridgeTab?.showAllCompositorLayers() }
                    .help("Check every layer.")
                Spacer()
                Button("Reset Raster Counts") { bridgeTab?.resetCompositorLayerRasterCounts() }
                    .help("Count the tiles rastered from now on.")
            }
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("#", value: \.position) { layer in
                    HStack(spacing: 4) {
                        Toggle("", isOn: Binding(get: { !layer.hidden }, set: { bridgeTab?.setCompositorLayer(layer.layerID, hidden: !$0) }))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .accessibilityLabel("Show \(layer.number)")
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(rgb: layer.outlineRGB))
                            .frame(width: 10, height: 10)
                        Text(layer.number).monospacedDigit()
                    }
                }
                .width(min: 70, ideal: 80)
                TableColumn("Layer", value: \.name) { layer in Text(layer.name).help(layer.name) }
                    .width(min: 120, ideal: 200)
                TableColumn("Raster Space", value: \.rasterSpace) { layer in Text(layer.rasterSpace).help(layer.rasterSpace) }
                    .width(min: 100, ideal: 180)
                TableColumn("Elements", value: \.elements) { layer in Text(layer.elements).help(layer.nodes) }
                TableColumn("Holds", value: \.holds) { layer in Text(layer.holds) }
                TableColumn("Shown by Window Server", value: \.shownByWindowServer) { layer in Text(layer.shownByWindowServer).help(layer.shownByWindowServer) }
                TableColumn("Rastered", value: \.tilesRasteredSinceReset) { layer in
                    Text(layer.tilesRasteredSinceReset == 0 ? "" : String(layer.tilesRasteredSinceReset))
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .help(layer.rasterCausesSinceReset)
                }
                .width(min: 60, ideal: 70)
            }
            .accessibilityIdentifier("compositor-layers-list")
            ScrollView {
                Text(details)
                    .font(.system(size: 11).monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 130)
            .accessibilityIdentifier("compositor-layers-details")
            if let layers {
                Text(layers.summaryOfLastFrame).font(.callout)
                    .accessibilityIdentifier("compositor-layers-summary")
                if !layers.summarySinceReset.isEmpty {
                    Text(layers.summarySinceReset).font(.callout)
                }
                if !layers.tileHighlights.isEmpty {
                    HStack(spacing: 10) {
                        Text("Tiles rastered are highlighted by why:")
                        ForEach(layers.tileHighlights, id: \.rasterCause) { highlight in
                            HStack(spacing: 3) {
                                Rectangle().fill(Color(rgb: highlight.rgb)).frame(width: 9, height: 9)
                                Text(highlight.rasterCause)
                            }
                        }
                    }
                    .font(.callout)
                }
            } else {
                Text("The active tab has presented no frame since the layers were shown.")
                    .font(.callout)
                    .accessibilityIdentifier("compositor-layers-summary")
            }
        }
        .padding(12)
        .frame(minWidth: 700, minHeight: 360)
        .onReceive(timer) { _ in refresh() }
        .onAppear { refresh() }
        .onChange(of: selection) { old, new in
            if let added = new.subtracting(old).first { lastClicked = added }
            bridgeTab?.setSelectedCompositorLayers(new.map { NSNumber(value: $0) })
        }
        .onDisappear {
            // NB: As in the Qt frontend, closing the list stops showing the layers.
            DebugModel.shared.showsCompositorLayers = false
            DispatchQueue.main.async { BrowserController.shared.browserWindowBecomesMainAgain() }
        }
    }

    private func refresh() {
        let active = BrowserController.shared.activeBrowserTab
        if active !== tab {
            tab = active
            selection = []
        }
        let next = bridgeTab?.compositorLayers
        layers = next
        // The rows of layers that left the stack go with the selection.
        let ids = Set((next?.layers ?? []).map(\.layerID))
        if !selection.isSubset(of: ids) {
            selection = selection.intersection(ids)
        }
    }

    private var details: String {
        guard let layers else { return "" }
        let selected = rows.filter { selection.contains($0.layerID) }
        guard let layer = selected.first(where: { $0.layerID == lastClicked }) ?? selected.first else {
            return (["Select layers to see their tiles and the elements that made them. Cmd-click or Shift-click selects more than one."]
                + (layers.notes.isEmpty ? [] : [""] + layers.notes)).joined(separator: "\n")
        }
        var lines: [String] = []
        if selected.count > 1 { lines.append("\(selected.count) layers selected; this one was clicked last:") }
        lines.append("\(layer.number) \(layer.name)")
        lines.append("Raster space: \(layer.rasterSpace)")
        if !layer.nodes.isEmpty {
            lines.append("Nodes its name or raster space mentions:")
            lines += layer.nodes.split(separator: "\n").map { "  \($0)" }
        }
        lines.append("Holds: \(layer.holds)")
        lines.append("Shown by the window server: \(layer.shownByWindowServer)")
        lines.append("Tiles rastered since reset: \(layer.tilesRasteredSinceReset)" + (layer.rasterCausesSinceReset.isEmpty ? "" : " (\(layer.rasterCausesSinceReset))"))
        lines.append(layer.placement)
        if !layer.notes.isEmpty {
            lines.append("Notes of its nodes:")
            lines += layer.notes.map { "  \($0)" }
        }
        return lines.joined(separator: "\n")
    }
}

extension LBCompositorLayer: @retroactive Identifiable {
    public var id: UInt64 { layerID }
}

private extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xff) / 255, green: Double((rgb >> 8) & 0xff) / 255, blue: Double(rgb & 0xff) / 255)
    }
}
