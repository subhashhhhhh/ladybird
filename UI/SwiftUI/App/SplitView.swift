/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// Tabs shown side by side in the window, each in a pane of its own (LAD-53). They follow one another in their Space's
// list, in one folder, and the sidebar shows them as one row. The pane of the tab the window shows is the current one:
// the address field and the menus act on it.
struct TabSplit: Identifiable, Equatable {
    var id = UUID().uuidString
    var tabIDs: [UInt64]
    // Each pane's share of the width, in the order of tabIDs.
    var fractions: [Double]

    static let maximumPanes = 3
    static let minimumFraction = 0.15

    init(tabIDs: [UInt64]) {
        self.tabIDs = tabIDs
        fractions = Array(repeating: 1 / Double(tabIDs.count), count: tabIDs.count)
    }
}

extension WindowModel {
    func split(containing tabID: UInt64?) -> TabSplit? {
        guard let tabID else { return nil }
        return splits.first { $0.tabIDs.contains(tabID) }
    }

    // The split the window shows: that of the tab it shows.
    var shownSplit: TabSplit? { split(containing: selectedTabID) }

    // Whether the tab can go beside the tab the window shows: both in the list, in one Space, and room for a pane.
    func canSplit(_ tab: TabModel) -> Bool {
        guard let shown = selectedTab, shown.id != tab.id, !shown.isPinned, !tab.isPinned, shown.spaceID == tab.spaceID else { return false }
        if let split = split(containing: shown.id) {
            return !split.tabIDs.contains(tab.id) && split.tabIDs.count < TabSplit.maximumPanes
        }
        return true
    }

    // The tab goes beside the tab the window shows, on its right, in a split of the two, or in the split it is in.
    func openInSplitView(_ tab: TabModel) {
        guard canSplit(tab), let shown = selectedTab else { return }
        removeFromSplit(tab, reselect: false)
        if let index = splits.firstIndex(where: { $0.tabIDs.contains(shown.id) }) {
            splits[index].tabIDs.append(tab.id)
            splits[index].fractions = Array(repeating: 1 / Double(splits[index].tabIDs.count), count: splits[index].tabIDs.count)
        } else {
            splits.append(TabSplit(tabIDs: [shown.id, tab.id]))
        }
        // NB: After the split's last tab, in its folder, so that the sidebar's row has them together.
        tab.folderID = shown.folderID
        let members = split(containing: shown.id)?.tabIDs ?? []
        var order = listTabs.filter { $0.id != tab.id }
        let last = order.lastIndex { members.contains($0.id) } ?? order.endIndex - 1
        order.insert(tab, at: last + 1)
        reorderList(order)
        arrangeFolders()
        select(tab)
        saveSidebar()
    }

    // The tab leaves its split and shows alone; a split left with one tab ends.
    func removeFromSplit(_ tab: TabModel, reselect: Bool = true) {
        guard let index = splits.firstIndex(where: { $0.tabIDs.contains(tab.id) }) else { return }
        splits[index].tabIDs.removeAll { $0 == tab.id }
        if splits[index].tabIDs.count < 2 {
            splits.remove(at: index)
        } else {
            splits[index].fractions = Array(repeating: 1 / Double(splits[index].tabIDs.count), count: splits[index].tabIDs.count)
        }
        if reselect {
            select(tab)
        }
    }

    func closeSplitView(_ splitID: String) {
        splits.removeAll { $0.id == splitID }
    }

    func setSplitFractions(_ splitID: String, _ fractions: [Double]) {
        guard let index = splits.firstIndex(where: { $0.id == splitID }), splits[index].fractions.count == fractions.count else { return }
        splits[index].fractions = fractions
    }

    // A split keeps only tabs that are still in this window's list, in its first tab's Space and folder.
    func pruneSplits() {
        var pruned: [TabSplit] = []
        for var split in splits {
            let members = split.tabIDs.compactMap { id in tabs.first { $0.id == id && !$0.isPinned } }
            guard let first = members.first else { continue }
            let kept = members.filter { $0.spaceID == first.spaceID && $0.folderID == first.folderID }.map(\.id)
            guard kept.count >= 2 else { continue }
            if kept != split.tabIDs {
                split.tabIDs = kept
                split.fractions = Array(repeating: 1 / Double(kept.count), count: kept.count)
            }
            pruned.append(split)
        }
        if pruned != splits {
            splits = pruned
        }
    }
}

// The panes of a split, side by side, with a divider between each two that the pointer drags.
struct SplitPages<Pane: View>: View {
    let window: WindowModel
    let split: TabSplit
    @ViewBuilder let pane: (TabModel, Bool) -> Pane

    private static var gap: CGFloat { 8 }
    @State private var dragStart: [Double]?

    var body: some View {
        let tabs = split.tabIDs.compactMap { id in window.tabs.first { $0.id == id } }
        GeometryReader { geometry in
            let available = max(geometry.size.width - Self.gap * CGFloat(max(tabs.count - 1, 0)), 1)
            HStack(spacing: 0) {
                ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                    pane(tab, tab.id == window.selectedTabID)
                        .frame(width: available * CGFloat(split.fractions.indices.contains(index) ? split.fractions[index] : 1 / Double(tabs.count)))
                    if index < tabs.count - 1 {
                        divider(after: index, available: available)
                    }
                }
            }
        }
    }

    private func divider(after index: Int, available: CGFloat) -> some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: Self.gap)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay(Capsule().fill(.white.opacity(0.35)).frame(width: 3, height: 32))
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let start = dragStart ?? split.fractions
                    if dragStart == nil { dragStart = start }
                    let delta = Double(value.translation.width / available)
                    let pair = start[index] + start[index + 1]
                    let left = min(max(start[index] + delta, TabSplit.minimumFraction), pair - TabSplit.minimumFraction)
                    var fractions = start
                    fractions[index] = left
                    fractions[index + 1] = pair - left
                    window.setSplitFractions(split.id, fractions)
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityHidden(true)
    }
}
