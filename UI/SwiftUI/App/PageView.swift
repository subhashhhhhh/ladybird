/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import AppKit
import LadybirdBridge
import Observation
import SwiftUI

// What the page view reports about the frames it shows. For the debug panel and tests; a loading indicator must use the
// tab's isLoading, not this: the first frame of a page can come before it finished loading, and be blank.
@Observable
@MainActor
final class PageFrameModel {
    // Whether a frame has been shown since the tab was set. The engine reports only the first frame of each remote layer.
    fileprivate(set) var hasPresentedFrame = false
    // In device pixels.
    fileprivate(set) var viewportSize = CGSize.zero
}

// Shows a tab's page, clipped to rounded corners.
struct PageView: NSViewRepresentable {
    let tab: TabModel?
    let frameModel: PageFrameModel
    var cornerRadius: CGFloat = 10
    // Whether nothing of the tab's is shown here: there is no tab, or one of Spinne's own pages is over it.
    var isInert = false
    // A click in the page, as in a pane of a split view that isn't the current one.
    var onMouseDown: (() -> Void)?

    func makeNSView(context: Context) -> LBPageView {
        let view = LBPageView(frame: .zero)
        view.cornerRadius = cornerRadius
        view.setAccessibilityIdentifier("page-view")
        view.onFrameChange = { [weak view, frameModel] in
            guard let view else { return }
            MainActor.assumeIsolated {
                frameModel.hasPresentedFrame = view.hasPresentedFrame
                frameModel.viewportSize = view.viewportSize
            }
        }
        view.tab = tab?.bridgeTab
        view.inert = isInert
        view.onMouseDown = onMouseDown
        return view
    }

    func updateNSView(_ view: LBPageView, context: Context) {
        view.cornerRadius = cornerRadius
        view.onMouseDown = onMouseDown
        if view.tab !== tab?.bridgeTab {
            view.tab = tab?.bridgeTab
        }
        view.inert = isInert
    }

    static func dismantleNSView(_ view: LBPageView, coordinator: ()) {
        view.tab = nil
        view.onFrameChange = nil
        view.onMouseDown = nil
    }
}
