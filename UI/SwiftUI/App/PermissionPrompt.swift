/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// A site's request for the camera, microphone, location or notifications (LAD-35), at the top left of its page, under
// the address field, as the Qt frontend's PermissionPromptPopover. Every answer is a plain button: the browser
// recommends none. Escape dismisses it, which decides nothing.
struct PermissionPromptCard: View {
    let tab: TabModel
    let prompt: LBPermissionPrompt
    @State private var deviceIndex = 0

    private var symbol: String {
        switch prompt.feature {
        case "camera": "video"
        case "microphone": "mic"
        case "location": "location"
        default: "bell"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(.tint)
                    .frame(width: 32, height: 32)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityHidden(true)
                Text(verbatim: prompt.title)
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("permission-prompt-title")
            }
            if let detail = prompt.detail {
                Text(verbatim: detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("permission-prompt-detail")
            }
            if !prompt.deviceNames.isEmpty {
                Picker("Device", selection: $deviceIndex) {
                    ForEach(Array(prompt.deviceNames.enumerated()), id: \.offset) { index, name in
                        Text(verbatim: name).tag(index)
                    }
                }
                .accessibilityIdentifier("permission-prompt-device")
            }
            VStack(spacing: 6) {
                if prompt.isSystemNotice {
                    button("Open Settings", id: "permission-open-settings") {
                        tab.openSystemSettingsForPermissionPrompt()
                        tab.answerPermissionPrompt(.dismissed, deviceIndex: -1)
                    }
                    button("Not now", id: "permission-not-now") { tab.answerPermissionPrompt(.dismissed, deviceIndex: -1) }
                } else {
                    button(prompt.offersOneTimeGrant ? "Allow while visiting the site" : "Allow", id: "permission-allow") {
                        tab.answerPermissionPrompt(.allowAlways, deviceIndex: deviceIndex)
                    }
                    if prompt.offersOneTimeGrant {
                        button("Allow this time", id: "permission-allow-once") {
                            tab.answerPermissionPrompt(.allowOnce, deviceIndex: deviceIndex)
                        }
                    }
                    button("Never allow", id: "permission-block") { tab.answerPermissionPrompt(.block, deviceIndex: deviceIndex) }
                }
            }
        }
        .padding(14)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .padding(10)
        .onExitCommand { tab.answerPermissionPrompt(.dismissed, deviceIndex: -1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Permission request")
        .accessibilityIdentifier("permission-prompt")
        .onAppear {
            deviceIndex = max(prompt.defaultDeviceIndex, 0)
            tab.permissionPromptWasShown()
        }
    }

    private func button(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .accessibilityIdentifier(id)
    }
}

// The page's site settings (LAD-35), from its icon in the address field: what the user decided for each permission the
// site has, or that the page asked for, each changeable, and Reset, as the Qt frontend's SiteSettingsPopover.
struct SiteSettingsView: View {
    let tab: TabModel

    private static let labels = ["camera": "Camera", "microphone": "Microphone", "location": "Location", "notifications": "Notifications"]
    private static let symbols = ["camera": "video", "microphone": "mic", "location": "location", "notifications": "bell"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let site = tab.permissionSite {
                Text(verbatim: site)
                    .font(.headline)
                    .accessibilityIdentifier("site-settings-site")
                if tab.sitePermissions.isEmpty {
                    Text("This site hasn't asked for any permissions.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("site-settings-empty")
                }
                ForEach(tab.sitePermissions, id: \.feature) { permission in
                    HStack {
                        Image(systemName: Self.symbols[permission.feature] ?? "questionmark")
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        Picker(Self.labels[permission.feature] ?? permission.feature, selection: Binding(
                            get: { permission.decision },
                            set: { tab.bridgeTab?.setSitePermission(permission.feature, decision: $0) }
                        )) {
                            Text("Allow").tag(LBSitePermissionDecision.allow)
                            // A one-time grant can be kept while it lasts, but not given from here.
                            if permission.oneTimeGrantIsLive || permission.decision == .allowOnce {
                                Text("Allow this time").tag(LBSitePermissionDecision.allowOnce)
                            }
                            Text("Ask").tag(LBSitePermissionDecision.ask)
                            Text("Block").tag(LBSitePermissionDecision.block)
                        }
                        .accessibilityIdentifier("site-permission-\(permission.feature)")
                    }
                }
                if tab.sitePermissions.contains(where: { $0.decision != .ask }) {
                    Button("Reset Permissions") { tab.bridgeTab?.resetSitePermissions() }
                        .accessibilityIdentifier("site-settings-reset")
                }
            } else {
                Text(verbatim: tab.title.isEmpty ? "This page" : tab.title)
                    .font(.headline)
                    .lineLimit(1)
                Text("This page isn't from a website, so it has no site settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("site-settings-empty")
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("site-settings")
    }
}
