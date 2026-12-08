/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// The Task Manager (LAD-45), as the Qt frontend's ProcessManagerWindow: the browser's processes, each site's under it,
// with their CPU and memory, updated every second, and End Process for one of them.
struct TaskRow: Identifiable, Hashable {
    let id: String
    let kind: LBTaskRowKind
    let name: String
    let note: String?
    let hasUsage: Bool
    let cpuPercent: Double
    let memoryBytes: UInt64
    let pid: Int32
    let childID: UInt64
    let canEnd: Bool
    let children: [TaskRow]?

    init(_ row: LBTaskRow) {
        id = row.identifier
        kind = row.kind
        name = row.name
        note = row.note
        hasUsage = row.hasUsage
        cpuPercent = row.cpuPercent
        memoryBytes = row.memoryBytes
        pid = row.pid
        childID = row.childID
        canEnd = row.canEnd
        children = row.children?.map(TaskRow.init)
    }

    func matches(_ search: String) -> Bool {
        name.localizedCaseInsensitiveContains(search) || (pid != 0 && String(pid).contains(search))
            || (children ?? []).contains { $0.matches(search) }
    }
}

@MainActor
@Observable
final class TaskManagerModel {
    private(set) var rows: [TaskRow] = []
    private(set) var summary = ""
    private var timer: Timer?

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        guard let snapshot = LBHub.taskManagerSnapshot() else { return }
        rows = snapshot.rows.map(TaskRow.init)
        let sites = snapshot.siteCount == 1 ? "1 site" : "\(snapshot.siteCount) sites"
        let processes = snapshot.processCount == 1 ? "1 process" : "\(snapshot.processCount) processes"
        summary = "CPU \(Self.cpuText(snapshot.totalCPUPercent))    Memory \(Self.memoryText(snapshot.totalMemoryBytes))    \(sites) · \(processes)"
    }

    func row(withID id: String) -> TaskRow? {
        func find(_ rows: [TaskRow]) -> TaskRow? {
            for row in rows {
                if row.id == id { return row }
                if let found = find(row.children ?? []) { return found }
            }
            return nil
        }
        return find(rows)
    }

    static func cpuText(_ percent: Double) -> String {
        percent.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    static func memoryText(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}

struct TaskManagerView: View {
    @State private var model = TaskManagerModel()
    @State private var selection: TaskRow.ID?
    @State private var search = ""
    @State private var endFailure: String?

    private var shownRows: [TaskRow] {
        search.isEmpty ? model.rows : model.rows.filter { $0.kind != .group && $0.matches(search) }
    }

    private var selectedProcess: TaskRow? {
        guard let selection, let row = model.row(withID: selection), row.kind == .process else { return nil }
        return row
    }

    var body: some View {
        VStack(spacing: 0) {
            Table(shownRows, children: \.children, selection: $selection) {
                TableColumn("Name") { row in
                    HStack(spacing: 6) {
                        Text(verbatim: row.name)
                            .fontWeight(row.kind == .site || row.kind == .group ? .semibold : .regular)
                            .foregroundStyle(row.kind == .group ? .secondary : .primary)
                        if let note = row.note {
                            Text(verbatim: note)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    .help(row.name)
                    .accessibilityIdentifier("task-row-name")
                }
                .width(min: 220, ideal: 360)
                TableColumn("CPU") { row in
                    Text(row.hasUsage ? TaskManagerModel.cpuText(row.cpuPercent) : "")
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 60, ideal: 70)
                TableColumn("Memory") { row in
                    Text(row.hasUsage ? TaskManagerModel.memoryText(row.memoryBytes) : "")
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 70, ideal: 90)
                TableColumn("PID") { row in
                    Text(row.pid != 0 ? String(row.pid) : "")
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 50, ideal: 70)
            }
            .accessibilityIdentifier("task-manager-processes")
            .contextMenu(forSelectionType: TaskRow.ID.self) { ids in
                if let id = ids.first, let row = model.row(withID: id), row.kind == .process {
                    Button("End Process") { end(row) }
                        .disabled(!row.canEnd)
                    Button("Copy PID") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(row.pid), forType: .string)
                    }
                }
            }
            Divider()
            HStack {
                Text(model.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help("Total CPU and memory for all of the browser's processes. Updates every second.")
                    .accessibilityIdentifier("task-manager-summary")
                Spacer()
                Button("End Process") {
                    if let row = selectedProcess { end(row) }
                }
                .disabled(!(selectedProcess?.canEnd ?? false))
                .accessibilityIdentifier("task-manager-end-button")
            }
            .padding(10)
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search processes")
        .frame(minWidth: 560, minHeight: 300)
        .onAppear { model.start() }
        .onDisappear {
            model.stop()
            // NB: After AppKit has taken the window away.
            DispatchQueue.main.async { BrowserController.shared.browserWindowBecomesMainAgain() }
        }
        .alert("Unable to end process", isPresented: Binding(get: { endFailure != nil }, set: { if !$0 { endFailure = nil } })) {
            Button("OK") { endFailure = nil }
        } message: {
            Text(endFailure ?? "")
        }
    }

    private func end(_ row: TaskRow) {
        guard row.canEnd else { return }
        if !LBHub.endProcess(withChildID: row.childID) {
            endFailure = "Could not end process \(row.pid)"
        }
        model.refresh()
    }
}
