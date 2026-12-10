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
    // Each session's downloads, the newest first, for the downloads panel (LAD-70).
    private(set) var normalItems = LBHub.downloads(forPrivate: false)
    private(set) var privateItems = LBHub.downloads(forPrivate: true)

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

    func items(isPrivate: Bool) -> [LBDownloadItem] {
        isPrivate ? privateItems : normalItems
    }

    private func update() {
        normalSession = LBHub.downloadsSummary(forPrivate: false)
        privateSession = LBHub.downloadsSummary(forPrivate: true)
        normalItems = LBHub.downloads(forPrivate: false)
        privateItems = LBHub.downloads(forPrivate: true)
    }
}

// At the right of the sidebar's Spaces row, once the window's session has downloads: an arrow, ringed with the
// progress of those in progress. It opens about:downloads (LAD-32).
struct DownloadsButton: View {
    let window: WindowModel
    // At the foot of the sidebar (LAD-66) it is always there, a ringed arrow, as in the design.
    var showsWhenEmpty = false
    private let downloads = DownloadsModel.shared
    @State private var isShowingPanel = false

    var body: some View {
        let summary = downloads.summary(isPrivate: window.isPrivate)
        if summary.hasDownloads || showsWhenEmpty {
            Button {
                isShowingPanel.toggle()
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
            // The panel of downloads, from the button (LAD-70).
            .popover(isPresented: $isShowingPanel, arrowEdge: .top) {
                DownloadsPanel(window: window) { isShowingPanel = false }
            }
        }
    }
}

// The downloads, newest first, in a panel from the sidebar's button (LAD-70): each with its file's own icon; one in
// progress as a thread being drawn, with Pause and Cancel; a finished one with its size, its site and its time, and Show
// in Finder; one that failed with why, and Try Again if it can go on.
struct DownloadsPanel: View {
    let window: WindowModel
    let onClose: () -> Void
    private let downloads = DownloadsModel.shared

    var body: some View {
        let items = downloads.items(isPrivate: window.isPrivate)
        let active = items.filter { $0.status == .inProgress || $0.status == .paused }.count
        VStack(spacing: 0) {
            HStack {
                Text("Downloads").font(.system(size: 14, weight: .bold)).foregroundStyle(Spinne.ink)
                Spacer()
                if active > 0 {
                    Text("\(active) in progress").font(.system(size: 12)).foregroundStyle(Spinne.ink2)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)
            if items.isEmpty {
                Text("Files you download show here.")
                    .font(.system(size: 13))
                    .foregroundStyle(Spinne.ink2)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(items.prefix(30).enumerated()), id: \.element.identifier) { index, item in
                            DownloadRow(item: item)
                                .overlay(alignment: .top) {
                                    if index > 0 { Rectangle().fill(Spinne.rule).frame(height: 1) }
                                }
                        }
                    }
                }
                .frame(maxHeight: 420)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Show All Downloads") {
                    onClose()
                    NativePage.open(.downloads, in: window)
                }
                .accessibilityIdentifier("downloads-show-all")
                Spacer()
                Button("Clear List") { LBHub.clearInactiveDownloads(forPrivate: window.isPrivate) }
                    .foregroundStyle(Spinne.ink2)
                    .disabled(items.allSatisfy { $0.status == .inProgress || $0.status == .paused })
                    .accessibilityIdentifier("downloads-clear")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 13))
            .foregroundStyle(Spinne.brandInk)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Spinne.paper2)
            .overlay(alignment: .top) { Rectangle().fill(Spinne.rule).frame(height: 1) }
        }
        .frame(width: 400)
        .background(Spinne.surface)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Downloads")
        .accessibilityIdentifier("downloads-panel")
    }
}

// Every download, as a page of the browser window: what the panel's Show All Downloads opens.
struct DownloadsPageView: View {
    @Environment(\.nativePageSize) private var pageSize
    let window: WindowModel
    private let downloads = DownloadsModel.shared
    @State private var search = ""

    var body: some View {
        let all = downloads.items(isPrivate: window.isPrivate)
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let items = query.isEmpty ? all : all.filter { "\($0.fileName) \($0.host)".lowercased().contains(query) }
        let active = all.filter { $0.status == .inProgress || $0.status == .paused }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Downloads").font(.system(size: 28, weight: .bold)).tracking(-0.4).accessibilityAddTraits(.isHeader)
                        Text(all.isEmpty ? "Nothing yet" : (active > 0 ? "\(active) in progress" : "\(all.count) \(all.count == 1 ? "file" : "files")"))
                            .font(.system(size: 13)).foregroundStyle(Spinne.ink2)
                    }
                    Spacer()
                    let nothingToClear = all.allSatisfy { $0.status == .inProgress || $0.status == .paused }
                    HeaderButton(symbol: "xmark.circle", title: "Clear List") { LBHub.clearInactiveDownloads(forPrivate: window.isPrivate) }
                        .disabled(nothingToClear)
                        .opacity(nothingToClear ? 0.5 : 1)
                        .accessibilityIdentifier("downloads-page-clear")
                }
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Spinne.ink3)
                    TextField("Search downloads", text: $search)
                        .textFieldStyle(.plain)
                        .accessibilityIdentifier("downloads-page-search")
                }
                .font(.system(size: 14))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Spinne.rule))
                if items.isEmpty {
                    Text(all.isEmpty ? "Files you download show here." : "No downloads match.")
                        .font(.system(size: 13))
                        .foregroundStyle(Spinne.ink2)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.identifier) { index, item in
                            DownloadRow(item: item)
                                .overlay(alignment: .top) {
                                    if index > 0 { Rectangle().fill(Spinne.rule).frame(height: 1) }
                                }
                        }
                    }
                    .background(Spinne.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spinne.rule))
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, NativePageMetrics.top(pageSize))
            .padding(.bottom, 32)
            .frame(maxWidth: NativePageMetrics.contentWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .foregroundStyle(Spinne.ink)
        .background(Spinne.paper2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("downloads-page")
    }
}

private struct DownloadRow: View {
    let item: LBDownloadItem

    private var isActive: Bool { item.status == .inProgress || item.status == .paused }

    private var fraction: Double? {
        item.totalSize > 0 ? min(max(Double(item.downloadedSize) / Double(item.totalSize), 0), 1) : nil
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var line: String {
        switch item.status {
        case .inProgress, .paused:
            var parts = [item.totalSize > 0 ? "\(Self.size(item.downloadedSize)) of \(Self.size(item.totalSize))" : Self.size(item.downloadedSize)]
            if item.status == .paused {
                parts.append("Paused")
            } else if item.secondsRemaining >= 0 {
                let formatter = DateComponentsFormatter()
                formatter.unitsStyle = .full
                formatter.maximumUnitCount = 1
                if let left = formatter.string(from: max(item.secondsRemaining, 1)) { parts.append("about \(left) left") }
            }
            return parts.joined(separator: " · ")
        case .completed:
            var parts = [Self.size(item.totalSize > 0 ? item.totalSize : item.downloadedSize)]
            if !item.host.isEmpty { parts.append("from \(item.host)") }
            parts.append(Calendar.current.isDateInToday(item.createdTime)
                ? item.createdTime.formatted(date: .omitted, time: .shortened)
                : item.createdTime.formatted(.relative(presentation: .named)))
            return parts.joined(separator: " · ")
        case .canceled:
            return "Canceled"
        case .failed:
            return "Couldn't finish: \(item.error ?? "the download stopped")."
        @unknown default:
            return ""
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.path))
                .resizable()
                .frame(width: 34, height: 34)
                .opacity(item.status == .canceled ? 0.5 : 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Spinne.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if isActive {
                    ProgressThread(fraction: fraction, isPaused: item.status == .paused)
                        .frame(height: 8)
                }
                Text(line)
                    .font(.system(size: 12))
                    .foregroundStyle(item.status == .failed ? Spinne.danger : Spinne.ink2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            switch item.status {
            case .inProgress, .paused:
                Button {
                    if item.status == .paused { LBHub.resumeDownload(item.identifier) } else { LBHub.pauseDownload(item.identifier) }
                } label: {
                    Image(systemName: item.status == .paused ? "play.fill" : "pause.fill").font(.system(size: 11)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .accessibilityLabel(item.status == .paused ? "Resume" : "Pause")
                .accessibilityIdentifier("download-pause-button")
                Button { LBHub.cancelDownload(item.identifier) } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .accessibilityLabel("Cancel")
                .accessibilityIdentifier("download-cancel-button")
            case .completed:
                Button { LBHub.showDownload(inFinder: item.identifier) } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 12)).frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .help("Show in Finder")
                .accessibilityLabel("Show in Finder")
                .accessibilityIdentifier("download-show-button")
            case .failed, .canceled:
                if item.canResume {
                    Button("Try Again") { LBHub.resumeDownload(item.identifier) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("download-retry-button")
                }
            @unknown default:
                EmptyView()
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Spinne.ink.opacity(0.65))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if item.status == .completed { LBHub.openDownload(item.identifier) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.fileName)
        .accessibilityValue(line)
        .accessibilityIdentifier("download-row")
    }
}

// A download's progress as a thread drawn out across the row, with a bead at its end; unknown progress, a plain thread.
private struct ProgressThread: View {
    let fraction: Double?
    let isPaused: Bool

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let y = proxy.size.height / 2
            Path { path in
                path.move(to: CGPoint(x: 1, y: y))
                path.addQuadCurve(to: CGPoint(x: width - 1, y: y), control: CGPoint(x: width / 2, y: y + 3))
            }
            .stroke(Spinne.rule, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            if let fraction {
                Path { path in
                    path.move(to: CGPoint(x: 1, y: y))
                    path.addQuadCurve(to: CGPoint(x: width - 1, y: y), control: CGPoint(x: width / 2, y: y + 3))
                }
                .trim(from: 0, to: fraction)
                .stroke(isPaused ? Spinne.ink3 : Spinne.brandInk, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}
