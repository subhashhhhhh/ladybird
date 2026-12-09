/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// The content blocker's shield in the address row (LAD-24): how many things it kept the page from loading, and a
// popover to turn it off for the site, see what it blocked, and choose filter lists, as the Qt frontend's site settings
// show.
struct ContentBlockingButton: View {
    let tab: TabModel
    @State private var isShowingDetails = false

    private var isActive: Bool { tab.contentBlockingState == .enabled || tab.contentBlockingState == .noRules }

    private static func symbol(_ name: String) -> NSImage {
        NSImage(systemSymbolName: name, accessibilityDescription: "Content Blocking") ?? NSImage()
    }

    var body: some View {
        Button {
            isShowingDetails.toggle()
        } label: {
            HStack(spacing: 2) {
                Image(nsImage: Self.symbol(isActive ? "shield.lefthalf.filled" : "shield.slash"))
                    .renderingMode(.template)
                if isActive, !tab.blockedResources.isEmpty {
                    Text(verbatim: "\(tab.blockedResources.count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                }
            }
            .foregroundStyle(.white.opacity(isActive ? 0.8 : 0.5))
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .help(helpText)
        .accessibilityLabel("Content Blocking")
        .accessibilityValue(accessibilityValue)
        .accessibilityIdentifier("content-blocking-button")
        .popover(isPresented: $isShowingDetails, arrowEdge: .bottom) {
            ContentBlockingView(tab: tab)
        }
    }

    private var helpText: String {
        switch tab.contentBlockingState {
        case .enabled, .noRules:
            tab.blockedResources.isEmpty ? "Content blocking is on" : "Content blocking kept \(tab.blockedResources.count) items from loading"
        case .siteDisabled: "Content blocking is off for this site"
        case .disabled: "Content blocking is off"
        default: "Content blocking"
        }
    }

    private var accessibilityValue: String {
        switch tab.contentBlockingState {
        case .enabled, .noRules: "on, \(tab.blockedResources.count) blocked"
        case .siteDisabled: "off for this site"
        case .disabled: "off"
        default: "unavailable"
        }
    }
}

// The popover: a switch for the site, what was blocked, grouped by host, and the way to the filter lists.
struct ContentBlockingView: View {
    let tab: TabModel

    // The blocked hosts, the most blocked first, each with what kinds of things it had blocked.
    private var hosts: [(host: String, count: Int, kinds: String)] {
        var byHost: [String: [String]] = [:]
        for resource in tab.blockedResources {
            byHost[resource.host, default: []].append(resource.kind)
        }
        return byHost.map { host, kinds in
            (host, kinds.count, Array(Set(kinds)).sorted().joined(separator: ", "))
        }
        .sorted { $0.count != $1.count ? $0.count > $1.count : $0.host < $1.host }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Content Blocking").font(.headline)
                    if let site = tab.contentBlockingSite {
                        Text(site).font(.caption).foregroundStyle(.secondary)
                            .accessibilityIdentifier("content-blocking-site")
                    }
                }
                Spacer()
                Toggle("On for This Site", isOn: Binding(
                    get: { tab.contentBlockingState == .enabled || tab.contentBlockingState == .noRules },
                    set: { tab.bridgeTab?.setContentBlockingEnabledForSite($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(!tab.canToggleContentBlocking)
                    .accessibilityLabel("Content blocking on this site")
                    .accessibilityIdentifier("content-blocking-site-switch")
            }
            Text(summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("content-blocking-summary")
            if !hosts.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(hosts, id: \.host) { entry in
                            HStack {
                                Text(entry.host).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(entry.kinds).foregroundStyle(.secondary).lineLimit(1)
                                Text(verbatim: "\(entry.count)").monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("content-blocking-host")
                        }
                    }
                }
                .frame(maxHeight: 180)
            }
            Divider()
            Button("Filter Lists…") {
                BrowserController.shared.activateOrOpenTab(with: URL(string: "about:settings#blocking")!)
            }
            .accessibilityIdentifier("content-blocking-filter-lists-button")
        }
        .padding(16)
        .frame(width: 320)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("content-blocking")
    }

    private var summary: String {
        switch tab.contentBlockingState {
        case .enabled:
            tab.blockedResources.isEmpty ? "Nothing on this page was blocked." : "\(tab.blockedResources.count) items on this page were blocked."
        case .noRules: "No filter list is on. Turn one on in Filter Lists."
        case .siteDisabled: "Content blocking is off for this site."
        case .disabled: "Content blocking is off. Turn it on in Settings."
        default: "This page has no content blocking."
        }
    }
}
