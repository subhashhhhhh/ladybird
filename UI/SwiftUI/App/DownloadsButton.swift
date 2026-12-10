/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// The downloads of the normal and the private sessions, as the downloads button shows them. Updated on each change.
@MainActor
@Observable
final class DownloadsModel {
    static let shared = DownloadsModel()

    private(set) var normalSession = LBHub.downloadsSummary(forPrivate: false)
    private(set) var privateSession = LBHub.downloadsSummary(forPrivate: true)

    private init() {
        LBHub.onDownloadsChange = { [weak self] in
            MainActor.assumeIsolated {
                self?.update()
            }
        }
    }

    func summary(isPrivate: Bool) -> LBDownloadsSummary {
        isPrivate ? privateSession : normalSession
    }

    private func update() {
        normalSession = LBHub.downloadsSummary(forPrivate: false)
        privateSession = LBHub.downloadsSummary(forPrivate: true)
    }
}

// At the right of the sidebar's Spaces row, once the window's session has downloads: an arrow, ringed with the
// progress of those in progress. It opens about:downloads (LAD-32).
struct DownloadsButton: View {
    let window: WindowModel
    // At the foot of the sidebar (LAD-66) it is always there, a ringed arrow, as in the design.
    var showsWhenEmpty = false
    private let downloads = DownloadsModel.shared

    var body: some View {
        let summary = downloads.summary(isPrivate: window.isPrivate)
        if summary.hasDownloads || showsWhenEmpty {
            Button {
                if window.isPrivate {
                    window.openNewTab(url: URL(string: "about:downloads")!)
                } else {
                    BrowserController.shared.activateOrOpenTab(with: URL(string: "about:downloads")!)
                }
            } label: {
                ZStack {
                    if summary.activeCount > 0 || showsWhenEmpty {
                        Circle()
                            .stroke(.white.opacity(summary.activeCount > 0 ? 0.25 : 0.5), lineWidth: summary.activeCount > 0 ? 2 : 1.2)
                        if summary.progress >= 0 {
                            Circle()
                                .trim(from: 0, to: summary.progress)
                                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                    }
                    Image(systemName: "arrow.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .frame(width: showsWhenEmpty ? 20 : 18, height: showsWhenEmpty ? 20 : 18)
                // NB: The label goes on what the button shows, too: SwiftUI otherwise gave the button no AX description.
                .accessibilityLabel("Downloads")
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.white.opacity(0.7))
            .help(summary.tooltip.isEmpty ? "Downloads" : summary.tooltip)
            .accessibilityLabel("Downloads")
            .accessibilityValue(summary.activeCount > 0 ? summary.tooltip : "")
            .accessibilityIdentifier("downloads-button")
        }
    }
}
