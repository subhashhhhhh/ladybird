/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// The window's layout: a sidebar on the left, and the page as an inset card with rounded corners. For now the card shows
// whether the app can find the engine's helper processes, which is what the app target (LAD-7) has to prove. The page
// itself comes with LAD-11.
struct BrowserWindowView: View {
    private let helperStatus = HelperStatus.current()

    var body: some View {
        HStack(spacing: 0) {
            SidebarView()
                .frame(width: 240)

            PageCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Ladybird SwiftUI")
                        .font(.title2.weight(.semibold))
                    ForEach(helperStatus) { helper in
                        Label {
                            Text(helper.name).font(.body.monospaced())
                            Text(helper.path ?? "not found").foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: helper.path == nil ? "xmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(helper.path == nil ? .red : .green)
                        }
                    }
                    Text("Resources: \(LBEnvironment.resourceRoot)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding([.top, .bottom, .trailing], 8)
        }
        .background(Color(red: 0.16, green: 0.35, blue: 0.27))
        .ignoresSafeArea()
    }
}

private struct SidebarView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Leaves room for the window's close, minimize and zoom buttons, which sit over the sidebar.
            Color.clear.frame(height: 28)

            RoundedRectangle(cornerRadius: 8)
                .fill(.white.opacity(0.12))
                .frame(height: 32)
                .overlay(alignment: .leading) {
                    Text("Search or enter address")
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.horizontal, 10)
                }

            Spacer()
        }
        .padding(.horizontal, 10)
    }
}

private struct PageCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
    }
}

struct HelperStatus: Identifiable {
    let name: String
    let path: String?
    var id: String { name }

    // The helpers the Hub needs first. The app must find them next to its own executable.
    static func current() -> [HelperStatus] {
        ["ladybird-hub", "ladybird-render", "ladybird-net", "ladybird-gpu"].map {
            HelperStatus(name: $0, path: LBEnvironment.path(forHelperProcess: $0))
        }
    }
}
