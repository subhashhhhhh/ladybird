/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

import LadybirdBridge
import SwiftUI

// The welcome's steps after Make it yours (LAD-73), as in the onboarding mockups: Spaces, Pins, Search, Privacy, the
// web that was spun, and the card to keep. What each holds is applied at Start Browsing (WelcomeModel.finish).

// MARK: - Spaces

struct WelcomeSpacesList: View {
    @Bindable private var model = WelcomeModel.shared

    var body: some View {
        VStack(spacing: 10) {
            ForEach($model.spaceDrafts) { $draft in
                HStack(spacing: 14) {
                    SpaceIconView(icon: draft.icon, fallback: String(draft.name.prefix(1)).uppercased(), size: 17)
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(draft.theme.color, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        if draft.isNew {
                            TextField("Name", text: $draft.name)
                                .textFieldStyle(.plain)
                                .font(.system(size: 17, weight: .semibold))
                                .accessibilityIdentifier("welcome-space-name")
                        } else {
                            Text(verbatim: draft.name).font(.system(size: 17, weight: .semibold))
                        }
                        Text(verbatim: draft.isNew ? "New" : (draft.canChangeSignIns ? "Ready" : "Has tabs already"))
                            .font(.system(size: 14))
                            .foregroundStyle(Spinne.ink2)
                    }
                    Spacer()
                    Toggle("Own sign-ins", isOn: $draft.ownSignIns)
                        .toggleStyle(.switch)
                        .tint(Spinne.brand)
                        .disabled(!draft.canChangeSignIns)
                        .font(.system(size: 14))
                        .foregroundStyle(Spinne.ink2)
                        .accessibilityIdentifier("welcome-space-sign-ins")
                    if draft.isNew {
                        Button { model.removeSpaceDraft(draft.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Spinne.ink3)
                        .accessibilityLabel("Remove")
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 74)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spinne.rule))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text(verbatim: draft.name))
                .accessibilityIdentifier("welcome-space-row")
            }
            if model.spaceDrafts.count < 6 {
                Button { model.addSpaceDraft() } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .medium))
                            .frame(width: 46, height: 46)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Spinne.mark, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        Text("New Space").font(.system(size: 17))
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 74)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spinne.mark, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("welcome-new-space")
            }
        }
    }
}

// The Spaces as windows fanned out, the first in front, each in its own colour.
struct WelcomeSpacesPicture: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        let drafts = Array(model.spaceDrafts.prefix(3))
        ZStack {
            ForEach(Array(drafts.enumerated()).reversed(), id: \.element.id) { index, draft in
                let side = index == 0 ? 0 : (index == 1 ? -1 : 1)
                MiniSidebar(name: draft.name, icon: draft.icon, theme: draft.theme)
                    .frame(width: 236, height: 520)
                    .scaleEffect(index == 0 ? 1 : 0.86)
                    .opacity(index == 0 ? 1 : 0.7)
                    .offset(x: CGFloat(side) * 210)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 20)
        .accessibilityHidden(true)
    }
}

// A sidebar as a picture: lights, pinned tiles, the Space's name and a few rows.
private struct MiniSidebar: View {
    let name: String
    let icon: String
    let theme: SpaceTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0).frame(width: 10, height: 10) }
            }
            .padding(.bottom, 4)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.14)).frame(height: 42) }
            }
            HStack(spacing: 7) {
                SpaceIconView(icon: icon, fallback: String(name.prefix(1)).uppercased(), size: 11)
                Text(verbatim: name).font(.system(size: 13, weight: .semibold))
            }
            .padding(.top, 6)
            ForEach(0..<4) { index in
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.6)).frame(width: 14, height: 14)
                    RoundedRectangle(cornerRadius: 3).fill(.white.opacity(0.35)).frame(width: CGFloat(110 - index * 14), height: 8)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .background(.white.opacity(index == 0 ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer()
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(theme.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Pins

// The top of the sidebar as it will be, with the picked sites in it.
struct WelcomePinsPreview: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("\(model.pickedPins.count) picked · pick up to \(WelcomeModel.maximumPins)", systemImage: "pin.fill")
                .font(.system(size: 15))
                .foregroundStyle(Spinne.ink2)
                .accessibilityIdentifier("welcome-pins-count")
            Text("The top of your sidebar")
                .font(.system(size: 14))
                .foregroundStyle(Spinne.ink2)
                .padding(.top, 60)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(70), spacing: 10), count: 4), spacing: 10) {
                ForEach(0..<WelcomeModel.maximumPins, id: \.self) { index in
                    let url = index < model.pickedPins.count ? model.pickedPins[index] : nil
                    let site = url.flatMap { url in model.pinChoices.first { $0.url == url } }
                    ZStack {
                        if let site {
                            SiteIcon(site: site, size: 22)
                        }
                    }
                    .frame(width: 70, height: 52)
                    .background(.white.opacity(site == nil ? 0 : 0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        if site == nil {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        }
                    }
                }
            }
            .padding(14)
            .background(model.theme.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
        }
    }
}

struct WelcomePinsGrid: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 14) {
            ForEach(model.pinChoices, id: \.url) { site in
                let picked = model.pickedPins.contains(site.url)
                Button { WelcomeModel.shared.togglePin(site.url) } label: {
                    VStack(spacing: 8) {
                        SiteIcon(site: site, size: 30)
                        Text(verbatim: Self.name(of: site))
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1)
                        Text(verbatim: URL(string: site.url)?.host() ?? site.url)
                            .font(.system(size: 13))
                            .foregroundStyle(Spinne.ink2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .frame(height: 116)
                    .background(picked ? Spinne.tint : SpinneColor.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(picked ? Spinne.brand : Spinne.rule, lineWidth: picked ? 1.5 : 1))
                    .overlay(alignment: .topTrailing) {
                        if picked {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 20, height: 20)
                                .background(Spinne.brand, in: Circle())
                                .padding(10)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: Self.name(of: site)))
                .accessibilityValue(picked ? "selected" : "")
                .accessibilityAddTraits(picked ? .isSelected : [])
                .accessibilityIdentifier("welcome-pin-choice")
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // A site's name: its title's first part, or its host without "www.".
    static func name(of site: LBHistorySite) -> String {
        let host = (URL(string: site.url)?.host() ?? site.url).replacingOccurrences(of: "www.", with: "")
        guard let title = site.title?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { return host }
        let first = title.components(separatedBy: CharacterSet(charactersIn: "–—|·:-")).first?.trimmingCharacters(in: .whitespaces) ?? title
        return first.count > 18 || first.isEmpty ? host : first
    }
}

private struct SiteIcon: View {
    let site: LBHistorySite
    let size: CGFloat

    var body: some View {
        if let data = site.faviconPNG, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Text(verbatim: String((URL(string: site.url)?.host() ?? "?").replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased())
                .font(.system(size: size * 0.6, weight: .semibold))
                .foregroundStyle(Spinne.ink)
                .frame(width: size, height: size)
                .background(Spinne.tint, in: RoundedRectangle(cornerRadius: size * 0.22))
        }
    }
}

// MARK: - Search

struct WelcomeSearchChoices: View {
    @Bindable private var model = WelcomeModel.shared

    // Those the design offers, in its order, as far as the engine knows them.
    private var engines: [String] {
        let known = Set(LBCommandBarData.searchEngineNames())
        return ["Google", "DuckDuckGo", "Kagi", "Bing", "Ecosia", "Brave", "Startpage"].filter(known.contains)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Search with").font(.system(size: 19, weight: .semibold))
            FlowRows(items: engines, spacing: 10) { name in
                let selected = model.searchEngine == name
                Button { model.searchEngine = name } label: {
                    Text(verbatim: name)
                        .font(.system(size: 17, weight: selected ? .semibold : .regular))
                        .padding(.horizontal, 18)
                        .frame(height: 52)
                        .background(selected ? Spinne.tint : SpinneColor.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? Spinne.brand : Spinne.rule, lineWidth: selected ? 1.5 : 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: name))
                .accessibilityValue(selected ? "selected" : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("welcome-search-engine")
            }
            Toggle(isOn: $model.searchSuggestions) {
                Text(verbatim: "Show suggestions from \(model.searchEngine) as you type").font(.system(size: 16))
            }
            .toggleStyle(.checkbox)
            .tint(Spinne.brand)
            .accessibilityIdentifier("welcome-search-suggestions")
        }
    }
}

// Items in rows that wrap, left to right.
private struct FlowRows<Item: Hashable, Content: View>: View {
    let items: [Item]
    let spacing: CGFloat
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        FlowLayout(spacing: spacing) {
            ForEach(items, id: \.self) { content($0) }
        }
    }
}

private struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(widest, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// The command bar as it looks, finding a tab, a page, a search and commands, with its keys below.
struct WelcomeCommandBarPicture: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        VStack(spacing: 40) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Spinne.ink3)
                    Text("spinne").font(.system(size: 22))
                    Spacer()
                }
                .padding(.horizontal, 22)
                .frame(height: 70)
                Rectangle().fill(Spinne.rule).frame(height: 1)
                VStack(spacing: 4) {
                    row("square.on.square", "Your open tab", "Switch to this tab", "Tab", selected: true)
                    row("clock", "A page you visited", "From your history", "History", selected: false)
                    row("magnifyingglass", "spinne", "Search \(model.searchEngine)", "Search", selected: false)
                    row("sidebar.left", "Toggle Compact Mode", "Command", "⌘S", selected: false)
                }
                .padding(10)
            }
            .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Spinne.rule))
            .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
            HStack(spacing: 22) {
                key("⌘L", "Go anywhere")
                key("⌘T", "New tab")
                key("Tab", "Search a site")
            }
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 30)
        .accessibilityHidden(true)
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, _ tag: String, selected: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 36, height: 36)
                .background(Spinne.paper2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).font(.system(size: 17, weight: .semibold))
                Text(verbatim: detail).font(.system(size: 14)).foregroundStyle(Spinne.ink2)
            }
            Spacer()
            Text(verbatim: tag)
                .font(.system(size: 13))
                .padding(.horizontal, 9)
                .frame(height: 26)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Spinne.rule))
        }
        .padding(.horizontal, 12)
        .frame(height: 60)
        .background(selected ? Spinne.tint : SpinneColor.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func key(_ key: String, _ label: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: key)
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(.white, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Spinne.rule))
            Text(verbatim: label).font(.system(size: 17)).foregroundStyle(Spinne.ink2)
        }
    }
}

// MARK: - Privacy

struct WelcomePrivacyChoices: View {
    @Bindable private var model = WelcomeModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(spacing: 0) {
                row("shield.lefthalf.filled", "Block ads and trackers", "Filter lists, checked on this Mac before a page loads.",
                    isOn: $model.blocksAds, id: "welcome-block-ads")
                if let first = model.spaceDrafts.first, first.canChangeSignIns {
                    Rectangle().fill(Spinne.rule).frame(height: 1)
                    row("person.2.fill", "Separate sign-ins for \(first.name)",
                        "\(first.name) keeps its own cookies, so sites there don't see you signed in from other Spaces.",
                        isOn: $model.spaceDrafts[0].ownSignIns, id: "welcome-first-space-sign-ins")
                }
            }
            .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Spinne.rule))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "eye.slash").foregroundStyle(Spinne.ink2)
                Text("Need a clean slate? ⇧⌘N opens a private window, which forgets everything when it closes.")
                    .font(.system(size: 16))
                    .foregroundStyle(Spinne.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ symbol: String, _ title: String, _ detail: String, isOn: Binding<Bool>, id: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 40, height: 40)
                .background(Spinne.tint, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.system(size: 17, weight: .semibold))
                Text(verbatim: detail).font(.system(size: 14)).foregroundStyle(Spinne.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .tint(Spinne.brand)
                .labelsHidden()
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityIdentifier(id)
        }
        .padding(18)
    }
}

// Over the window-to-be: what blocking does on a page.
struct WelcomeBlockedBadge: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.blocksAds ? "shield.lefthalf.filled" : "shield.slash")
                .font(.system(size: 20))
            VStack(alignment: .leading, spacing: 1) {
                Text(model.blocksAds ? "Blocked" : "Not blocking").font(.system(size: 20, weight: .bold))
                Text(model.blocksAds ? "ads and trackers, before they load" : "ads and trackers load with the page")
                    .font(.system(size: 14))
                    .foregroundStyle(Spinne.ink2)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 68)
        .background(.white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Spinne.rule))
        .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
        .accessibilityHidden(true)
    }
}

// MARK: - The web, spun

struct WelcomeSpunNote: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        Text(verbatim: "Spun on \(model.spunDate.formatted(date: .long, time: .omitted)) · \(model.threads.count) threads · \(model.spaceDrafts.count) Space\(model.spaceDrafts.count == 1 ? "" : "s")")
            .font(.system(size: 16))
            .foregroundStyle(Spinne.ink2)
            .accessibilityIdentifier("welcome-spun-note")
    }
}

// A web with a node for each thread of the user's choices, labelled, around the spider.
struct WelcomeWebPicture: View {
    private var model: WelcomeModel { .shared }

    var body: some View {
        GeometryReader { proxy in
            let threads = model.threads
            let side = min(proxy.size.width, proxy.size.height) - 120
            let center = CGPoint(x: proxy.size.width / 2, y: side / 2 + 50)
            let radius = side / 2
            ZStack {
                WebDrawing(spokes: max(threads.count, 6), nodes: false)
                    .frame(width: side, height: side)
                    .position(center)
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 92, height: 92)
                    .position(center)
                ForEach(Array(threads.enumerated()), id: \.offset) { index, thread in
                    let angle = Double(index) / Double(max(threads.count, 6)) * 2 * .pi - .pi / 2
                    let point = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
                    VStack(spacing: 6) {
                        Image(systemName: thread.symbol)
                            .font(.system(size: 17))
                            .frame(width: 52, height: 52)
                            .background(.white, in: Circle())
                            .overlay(Circle().strokeBorder(Spinne.ink, lineWidth: 1.2))
                        Text(verbatim: thread.label)
                            .font(.system(size: 15))
                            .foregroundStyle(Spinne.ink2)
                            .fixedSize()
                    }
                    .position(x: point.x, y: point.y + 14)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your web")
        .accessibilityValue(Text(verbatim: model.threads.map(\.label).joined(separator: ", ")))
        .accessibilityIdentifier("welcome-web")
    }
}

// Spokes from the middle and rings between them, as a spider spins: drawn in ink, with a bead on each spoke's end.
struct WebDrawing: View {
    let spokes: Int
    var nodes = true

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let reach = min(size.width, size.height) / 2
            func at(_ index: Int, _ fraction: CGFloat) -> CGPoint {
                let angle = Double(index) / Double(spokes) * 2 * .pi - .pi / 2
                return CGPoint(x: center.x + cos(angle) * reach * fraction, y: center.y + sin(angle) * reach * fraction)
            }
            var web = Path()
            for index in 0..<spokes {
                web.move(to: center)
                web.addLine(to: at(index, 1))
            }
            for ring in 1...7 {
                let fraction = CGFloat(ring) / 7
                web.move(to: at(0, fraction))
                for index in 1...spokes { web.addLine(to: at(index % spokes, fraction)) }
            }
            context.stroke(web, with: .style(Spinne.ink.opacity(0.55)), lineWidth: 1)
            if nodes {
                for index in 0..<spokes {
                    let point = at(index, 1.06)
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)), with: .style(Spinne.ink))
                }
                context.fill(Path(ellipseIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10)), with: .style(Spinne.ink))
            }
        }
    }
}

// MARK: - Keep your web

struct WelcomeKeepActions: View {
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                action("square.and.arrow.down", "Save Image", id: "welcome-card-save") { note = WelcomeCard.save() }
                action("photo.on.rectangle", "Set as Wallpaper", id: "welcome-card-wallpaper") { note = WelcomeCard.setAsWallpaper() }
            }
            HStack(spacing: 12) {
                action("square.and.arrow.up", "Share…", id: "welcome-card-share") { WelcomeCard.share() }
                action("doc.on.doc", "Copy Image", id: "welcome-card-copy") { note = WelcomeCard.copy() }
            }
            Text(verbatim: note ?? "The card is made here, on this Mac, from what you chose; nothing is sent anywhere.")
                .font(.system(size: 15))
                .foregroundStyle(Spinne.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
                .accessibilityIdentifier("welcome-card-note")
        }
    }

    private func action(_ symbol: String, _ title: String, id: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Label(title, systemImage: symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .frame(height: 52)
                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Spinne.rule))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

// The card of the user's web: its front, a back that lists the threads, and the image made of it.
@MainActor
enum WelcomeCard {
    static let size = CGSize(width: 480, height: 640)

    private static var model: WelcomeModel { .shared }

    private static var owner: String {
        let first = NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? "Your web" : "\(first)’s web"
    }

    private static var line: String {
        var parts = ["Spun \(model.spunDate.formatted(date: .long, time: .omitted))"]
        if let source = model.sources.first(where: { model.broughtIn.contains($0.id) }) { parts.append("from \(source.browser)") }
        parts.append("\(model.spaceDrafts.count) Space\(model.spaceDrafts.count == 1 ? "" : "s")")
        if !model.pickedPins.isEmpty { parts.append("\(model.pickedPins.count) pins") }
        return parts.joined(separator: " · ")
    }

    struct Front: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34)
                    Text("Spinne").font(.system(size: 19, weight: .semibold))
                }
                WebDrawing(spokes: max(WelcomeCard.model.threads.count, 6))
                    .frame(width: 340, height: 340)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 30)
                Spacer(minLength: 0)
                Text(verbatim: WelcomeCard.owner)
                    .font(.system(size: 38, weight: .heavy))
                    .tracking(-1)
                Text(verbatim: WelcomeCard.line)
                    .font(.system(size: 16))
                    .foregroundStyle(Spinne.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            .foregroundStyle(Spinne.ink)
            .padding(32)
            .frame(width: WelcomeCard.size.width, height: WelcomeCard.size.height, alignment: .topLeading)
            .background(Spinne.paper2, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Spinne.rule))
        }
    }

    struct Back: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("The threads").font(.system(size: 24, weight: .bold)).padding(.bottom, 16)
                ForEach(Array(WelcomeCard.model.threads.enumerated()), id: \.offset) { _, thread in
                    HStack(spacing: 12) {
                        Image(systemName: thread.symbol).frame(width: 22)
                        Text(verbatim: thread.label).font(.system(size: 17))
                        Spacer()
                    }
                    .frame(height: 44)
                    .overlay(alignment: .bottom) { Rectangle().fill(Spinne.rule).frame(height: 1) }
                }
                Spacer()
            }
            .foregroundStyle(Spinne.ink)
            .padding(32)
            .frame(width: WelcomeCard.size.width, height: WelcomeCard.size.height, alignment: .topLeading)
            .background(Spinne.paper2, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Spinne.rule))
        }
    }

    // The card as the step shows it: tilted a little over a second card, and turned over on a press.
    struct Turnable: View {
        @State private var isTurned = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            VStack(spacing: 22) {
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(.white)
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Spinne.rule))
                        .frame(width: WelcomeCard.size.width, height: WelcomeCard.size.height)
                        .rotationEffect(.degrees(4))
                        .offset(x: 40, y: 20)
                    Group {
                        if isTurned { Back() } else { Front() }
                    }
                    .rotationEffect(.degrees(-2))
                    .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
                }
                .scaleEffect(0.82)
                .frame(width: WelcomeCard.size.width * 0.82 + 40, height: WelcomeCard.size.height * 0.82 + 30)
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { isTurned.toggle() }
                } label: {
                    Label("Turn it over", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 16, weight: .medium))
                        .padding(.horizontal, 16)
                        .frame(height: 40)
                        .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Spinne.rule))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("welcome-card-turn")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: WelcomeCard.owner))
            .accessibilityValue(Text(verbatim: WelcomeCard.line))
            .accessibilityIdentifier("welcome-card")
        }
    }

    // MARK: The image

    @MainActor
    private static func image(of view: some View, scale: CGFloat = 2) -> NSImage? {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
        renderer.scale = scale
        return renderer.nsImage
    }

    @MainActor
    private static func png(of view: some View, scale: CGFloat = 2) -> Data? {
        guard let image = image(of: view, scale: scale), let tiff = image.tiffRepresentation,
            let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        return bitmap.representation(using: .png, properties: [:])
    }

    @MainActor
    private static var cardPNG: Data? { png(of: Front().padding(24)) }

    // The card in the profile's folder, for sharing and the wallpaper.
    @MainActor
    private static func writeCard(named name: String, _ data: Data?) -> URL? {
        guard let data, let directory = LBSession.dataDirectory else { return nil }
        let url = URL(fileURLWithPath: directory).appending(path: name)
        return (try? data.write(to: url, options: .atomic)) == nil ? nil : url
    }

    @MainActor
    static func save() -> String? {
        guard let data = cardPNG else { return "The card couldn’t be drawn." }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "My Spinne web.png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (try? data.write(to: url, options: .atomic)) == nil ? "The card couldn’t be saved there." : "Saved to \(url.lastPathComponent)."
    }

    @MainActor
    static func copy() -> String? {
        guard let image = image(of: Front().padding(24)) else { return "The card couldn’t be drawn." }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        return "Copied. Paste it anywhere."
    }

    @MainActor
    static func share() {
        guard let url = writeCard(named: "Spinne web.png", cardPNG), let view = model.window?.nsWindow?.contentView else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: NSRect(x: 80, y: 200, width: 200, height: 52), of: view, preferredEdge: .maxY)
    }

    // The card on paper, the size of the main screen, as the desktop of every screen.
    @MainActor
    static func setAsWallpaper() -> String? {
        let screen = NSScreen.main?.frame.size ?? CGSize(width: 1728, height: 1117)
        let wallpaper = ZStack {
            Spinne.paper
            Front().scaleEffect(min(1, screen.height * 0.7 / WelcomeCard.size.height))
        }
        .frame(width: screen.width, height: screen.height)
        guard let url = writeCard(named: "Spinne wallpaper.png", png(of: wallpaper, scale: NSScreen.main?.backingScaleFactor ?? 2)) else {
            return "The wallpaper couldn’t be made."
        }
        for screen in NSScreen.screens {
            try? NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
        }
        return "Your desktop wears your web now."
    }
}
