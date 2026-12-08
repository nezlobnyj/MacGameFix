// Shared SwiftUI styling, layout helpers, artwork cache, and reusable UI components.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import ImageIO
import SwiftUI

extension FixState {
    var color: Color {
        switch self {
        case .installed: return .green
        case .outdated: return .blue
        case .half, .broken: return .orange
        case .noCarrier, .blocked: return .red
        default: return .secondary
        }
    }
}

extension EngineState {
    var color: Color {
        switch self {
        case .installed: return .green
        case .outdated, .half: return .orange
        default: return .secondary
        }
    }
}

/// The size of the window's content, for the sheets that hang from it.
private struct WindowSizeEnvironment: EnvironmentKey {
    static let defaultValue = CGSize.zero
}

private struct LiquidGlassEnvironment: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var windowSize: CGSize {
        get { self[WindowSizeEnvironment.self] }
        set { self[WindowSizeEnvironment.self] = newValue }
    }

    var liquidGlass: Bool {
        get { self[LiquidGlassEnvironment.self] }
        set { self[LiquidGlassEnvironment.self] = newValue }
    }
}

/// Applies macOS 27 Liquid Glass surface or classic translucent fill based on Settings.
struct MGFGlassSurfaceModifier: ViewModifier {
    @Environment(\.liquidGlass) private var liquidGlass
    let cornerRadius: CGFloat
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        if liquidGlass {
            let base: Glass = tint.map { .regular.tint($0.opacity(0.22)) } ?? .regular
            content.glassEffect(interactive ? base.interactive() : base, in: .rect(cornerRadius: cornerRadius))
        } else {
            content.background((tint ?? .secondary).opacity(tint != nil ? 0.12 : 0.08),
                               in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}

/// Applies macOS 27 Liquid Glass capsule or classic pill fill based on Settings.
struct MGFGlassCapsuleModifier: ViewModifier {
    @Environment(\.liquidGlass) private var liquidGlass
    let tint: Color?
    let interactive: Bool

    func body(content: Content) -> some View {
        if liquidGlass {
            let base: Glass = tint.map { .regular.tint($0.opacity(0.22)) } ?? .regular
            content.glassEffect(interactive ? base.interactive() : base, in: .capsule)
        } else {
            content.background((tint ?? .secondary).opacity(0.12), in: Capsule())
        }
    }
}

/// Applies macOS 27 `.glass` / `.glassProminent` or classic `.bordered` / `.borderedProminent`.
struct MGFGlassButtonModifier: ViewModifier {
    @Environment(\.liquidGlass) private var liquidGlass
    let prominent: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if liquidGlass {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            if prominent {
                content.buttonStyle(.borderedProminent)
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }
}

/// Groups sibling Liquid Glass controls horizontally in a macOS 27 `GlassEffectContainer` when enabled.
struct MGFGlassGroup<Content: View>: View {
    @Environment(\.liquidGlass) private var liquidGlass
    var spacing: CGFloat = 8
    @ViewBuilder let content: () -> Content

    var body: some View {
        if liquidGlass {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    content()
                }
            }
        } else {
            HStack(spacing: spacing) {
                content()
            }
        }
    }
}

extension View {
    func mgfGlassSurface(cornerRadius: CGFloat = 12, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(MGFGlassSurfaceModifier(cornerRadius: cornerRadius, tint: tint, interactive: interactive))
    }

    func mgfGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(MGFGlassCapsuleModifier(tint: tint, interactive: interactive))
    }

    func mgfGlassButton(prominent: Bool = false) -> some View {
        modifier(MGFGlassButtonModifier(prominent: prominent))
    }

    /// A Game Feel sheet: as large as its options want, and never larger than the
    /// window, whose edges cut off a sheet that does not fit. The form scrolls.
    func padSheetSize(in window: CGSize) -> some View {
        frame(width: window.width > 0 ? min(820, max(520, window.width - 40)) : 820,
              height: window.height > 0 ? min(860, max(400, window.height - 40)) : 860)
    }

    /// Caps a SwiftUI `Table`'s vertical height to its header plus populated
    /// rows so empty alternating stripes never fill space below the last row,
    /// while still scrolling whenever rows exceed the available window height.
    /// Also hides the horizontal scroll indicator to avoid macOS's legacy
    /// horizontal `NSScroller` vertical-knob rendering glitch.
    func fitTableToContent(rowCount: Int) -> some View {
        modifier(FitTableToContentModifier(rowCount: rowCount))
    }
}

private struct FitTableToContentModifier: ViewModifier {
    let rowCount: Int
    @State private var maxHeight: CGFloat?

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.never, axes: .horizontal)
            .background(TableHeightObserver(rowCount: rowCount) { maxHeight = $0 })
            .frame(maxHeight: maxHeight)
    }
}

private struct TableHeightObserver: NSViewRepresentable {
    let rowCount: Int
    var onHeight: (CGFloat) -> Void

    @MainActor
    final class Coordinator {
        var lastHeight: CGFloat = -1
        weak var tableView: NSTableView?
        var observers: [NSObjectProtocol] = []
        var onHeight: (CGFloat) -> Void

        init(onHeight: @escaping (CGFloat) -> Void) { self.onHeight = onHeight }
        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        func attach(from host: NSView) {
            if let tv = tableView, tv.window != nil {
                update()
                return
            }
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            tableView = nil

            var cur: NSView? = host.superview
            while let ancestor = cur {
                if let sv = matchingScrollView(in: ancestor, for: host),
                   let tv = sv.documentView as? NSTableView {
                    tableView = tv
                    sv.postsFrameChangedNotifications = true
                    tv.postsFrameChangedNotifications = true
                    observers.append(NotificationCenter.default.addObserver(
                        forName: NSView.frameDidChangeNotification, object: tv, queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.update() }
                    })
                    observers.append(NotificationCenter.default.addObserver(
                        forName: NSView.frameDidChangeNotification, object: sv, queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.update() }
                    })
                    update()
                    return
                }
                cur = ancestor.superview
            }
        }

        private func matchingScrollView(in root: NSView, for host: NSView) -> NSScrollView? {
            let hostRect = host.convert(host.bounds, to: root)
            var fallback: NSScrollView?
            func search(_ view: NSView) -> NSScrollView? {
                if let sv = view as? NSScrollView, sv.documentView is NSTableView, !sv.isHiddenOrHasHiddenAncestor {
                    let svRect = sv.convert(sv.bounds, to: root)
                    if !hostRect.isEmpty && svRect.intersects(hostRect) { return sv }
                    if fallback == nil { fallback = sv }
                }
                for sub in view.subviews {
                    if let found = search(sub) { return found }
                }
                return nil
            }
            return search(root) ?? fallback
        }

        func update() {
            guard let tv = tableView else { return }
            let header = tv.headerView?.frame.height ?? 28
            let count = tv.numberOfRows
            // Inset SwiftUI Tables add a 10 pt bottom margin below the last row
            // (and 15 pt when empty); include it so no vertical scrollbar appears
            // when all rows fit.
            let contentHeight: CGFloat = count > 0 ? tv.rect(ofRow: count - 1).maxY + 10 : 15
            let target = ceil(header + contentHeight)
            if abs(target - lastHeight) > 0.5 {
                lastHeight = target
                DispatchQueue.main.async { [weak self] in
                    self?.onHeight(target)
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onHeight: onHeight) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { context.coordinator.attach(from: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onHeight = onHeight
        DispatchQueue.main.async { context.coordinator.attach(from: nsView) }
    }
}

/// A game's cover, from Steam's own cache on this Mac (appcache/librarycache:
/// library_600x900.jpg, else header.jpg), made small once and kept.
@MainActor
final class PadCovers {
    static let shared = PadCovers()
    private var images: [String: NSImage] = [:]
    private var none: Set<String> = []
    private var shortcutIcons: [URL: NSImage] = [:]

    func shortcutIcon(at url: URL?) -> NSImage? {
        guard let url else { return nil }
        if let image = shortcutIcons[url] { return image }
        guard let image = NSImage(contentsOf: url), image.isValid else { return nil }
        shortcutIcons[url] = image
        return image
    }

    func image(_ appid: String) -> NSImage? {
        if let image = images[appid] { return image }
        if none.contains(appid) { return nil }
        let steam = Paths.home.appendingPathComponent("Library/Application Support/Steam")
        let dir = steam.appendingPathComponent("appcache/librarycache/\(appid)")
        var candidates = ["library_600x900.jpg", "header.jpg"].map { dir.appendingPathComponent($0) }
        if SteamShortcuts.isGameID(appid), let id = UInt64(appid).map({ String($0 >> 32) }) {
            let userdata = steam.appendingPathComponent("userdata")
            for user in ((try? FileManager.default.contentsOfDirectory(atPath: userdata.path)) ?? []).sorted() {
                let grid = userdata.appendingPathComponent(user).appendingPathComponent("config/grid")
                candidates += ["\(id)p.png", "\(id)p.jpg", "\(id).png", "\(id).jpg"].map { grid.appendingPathComponent($0) }
            }
        }
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 300,
              ] as CFDictionary)
        else { none.insert(appid); return nil }
        let image = NSImage(cgImage: thumb, size: NSSize(width: thumb.width, height: thumb.height))
        images[appid] = image
        return image
    }
}

struct GameNameCell: View {
    let game: InstalledGame
    var customized = false

    var body: some View {
        HStack(spacing: 10) {
            GameListIcon(game: game)
            Text(game.name).fontWeight(.regular)
                .foregroundStyle(customized ? Color.accentColor : Color.primary)
        }.help(game.executable?.path ?? game.name)
    }
}

/// Actual game artwork only; absent artwork adds no placeholder or empty frame.
struct GameListIcon: View {
    let game: InstalledGame

    var body: some View {
        if let image = PadCovers.shared.shortcutIcon(at: game.iconURL)
            ?? (game.isSteam ? PadCovers.shared.image(game.appid) : nil) {
            Image(nsImage: image).resizable().scaledToFit()
                .frame(width: 28, height: 28)
                .accessibilityHidden(true)
        }
    }
}

/// A game's cover at a height (Steam cover, else CrossOver shortcut icon, else gamepad).
struct PadCover: View {
    let appid: String
    let height: CGFloat
    var iconURL: URL? = nil

    var body: some View {
        Group {
            if let image = PadCovers.shared.image(appid) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: height * 2 / 3, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: height / 15))
            } else if let icon = PadCovers.shared.shortcutIcon(at: iconURL) {
                Image(nsImage: icon).resizable().scaledToFit()
                    .frame(width: height * 0.72, height: height * 0.72)
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "gamecontroller").foregroundStyle(.secondary)
                }
                .frame(width: height * 2 / 3, height: height)
                .clipShape(RoundedRectangle(cornerRadius: height / 15))
            }
        }
    }
}

/// Compact pill badge used in the unified Games list and status headers.
struct FeaturePill: View {
    let text: String
    var color: Color = .accentColor

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .mgfGlassCapsule(tint: color)
    }
}

/// Reusable pagination footer for tabular game lists.
struct PaginatedListFooter: View {
    let totalCount: Int
    let filteredCount: Int
    let emptyLabel: String
    let noMatchLabel: String
    @Binding var page: Int
    @Binding var perPage: Int
    let pages: Int
    var perPageHelp: String? = nil

    var body: some View {
        HStack {
            Text(totalCount == 0 ? emptyLabel
                 : filteredCount == 0 ? noMatchLabel : "\(filteredCount) game(s)")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
            let picker = Picker("Show", selection: $perPage) {
                ForEach([15, 25, 50, 100], id: \.self) { Text("\($0)").tag($0) }
            }
            .fixedSize()
            if let perPageHelp {
                picker.help(perPageHelp)
            } else {
                picker
            }
            Button { page = max(0, page - 1) } label: { Image(systemName: "chevron.left") }
                .disabled(page == 0)
            Text("Page \(min(page, pages - 1) + 1) of \(pages)").font(.caption).monospacedDigit()
            Button { page = min(pages - 1, page + 1) } label: { Image(systemName: "chevron.right") }
                .disabled(page >= pages - 1)
        }
    }
}

/// Shared searchable checkbox-list sheet scaffold for per-game selection dialogs.
struct GameSelectionSheet<Row: Identifiable, FooterLeading: View>: View {
    let title: String
    let subtitle: String?
    let rows: [Row]
    let rowTitle: (Row) -> String
    let rowDetail: (Row) -> String
    var rowNote: (Row) -> String? = { _ in nil }
    let isChecked: (Row) -> Bool
    var isRowDisabled: (Row) -> Bool = { _ in false }
    let setChecked: (Row, Bool) -> Void
    @Binding var search: String
    let emptyMessage: String
    let notes: [String]
    let error: String
    let disabled: Bool
    let saving: Bool
    let frameSize: CGSize
    let onCancel: () -> Void
    let onSave: () -> Void
    @ViewBuilder let footerLeading: () -> FooterLeading

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if let subtitle {
                Text(subtitle)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField("Search games", text: $search).textFieldStyle(.roundedBorder)
            List {
                ForEach(rows) { row in
                    Toggle(isOn: Binding(get: { isChecked(row) }, set: { setChecked(row, $0) })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(rowTitle(row))
                            Text(rowDetail(row)).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(rowDetail(row))
                            if let note = rowNote(row) {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(isRowDisabled(row))
                    .padding(.vertical, 3)
                }
            }
            .listStyle(.inset)
            .disabled(disabled)
            .overlay {
                if rows.isEmpty {
                    Text(emptyMessage)
                        .foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
            ForEach(notes, id: \.self) { note in
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !error.isEmpty {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                footerLeading()
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                MGFGlassGroup(spacing: 8) {
                    Button("Cancel") { onCancel() }.keyboardShortcut(.cancelAction).disabled(saving).mgfGlassButton()
                    Button("Save") { onSave() }.keyboardShortcut(.defaultAction).disabled(disabled).mgfGlassButton(prominent: true)
                }
            }
        }
        .padding(20)
        .frame(width: frameSize.width, height: frameSize.height)
    }
}
