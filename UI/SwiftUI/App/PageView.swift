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
    fileprivate(set) var hasPresentedFrame = false
    // In device pixels.
    fileprivate(set) var presentedFrameSize = CGSize.zero
    fileprivate(set) var viewportSize = CGSize.zero
    fileprivate(set) var frameCount = 0
}

// Shows a tab's page, clipped to rounded corners.
struct PageView: NSViewRepresentable {
    let tab: TabModel?
    let frameModel: PageFrameModel
    var cornerRadius: CGFloat = 10

    func makeNSView(context: Context) -> LBPageView {
        let view = LBPageView(frame: .zero)
        view.cornerRadius = cornerRadius
        view.setAccessibilityIdentifier("page-view")
        view.onFrameChange = { [weak view, frameModel] in
            guard let view else { return }
            MainActor.assumeIsolated {
                if view.hasPresentedFrame && view.presentedFrameSize != frameModel.presentedFrameSize {
                    frameModel.frameCount += 1
                }
                frameModel.hasPresentedFrame = view.hasPresentedFrame
                frameModel.presentedFrameSize = view.presentedFrameSize
                frameModel.viewportSize = view.viewportSize
            }
        }
        view.tab = tab?.bridgeTab
        return view
    }

    func updateNSView(_ view: LBPageView, context: Context) {
        view.cornerRadius = cornerRadius
        if view.tab !== tab?.bridgeTab {
            view.tab = tab?.bridgeTab
        }
    }

    static func dismantleNSView(_ view: LBPageView, coordinator: ()) {
        view.tab = nil
        view.onFrameChange = nil
    }
}
