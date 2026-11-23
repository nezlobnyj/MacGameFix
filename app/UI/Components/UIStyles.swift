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

extension EnvironmentValues {
    var windowSize: CGSize {
        get { self[WindowSizeEnvironment.self] }
        set { self[WindowSizeEnvironment.self] = newValue }
    }
}

extension View {
    /// A Game Feel sheet: as large as its options want, and never larger than the
    /// window, whose edges cut off a sheet that does not fit. The form scrolls.
    func padSheetSize(in window: CGSize) -> some View {
        frame(width: window.width > 0 ? min(820, max(520, window.width - 40)) : 820,
              height: window.height > 0 ? min(860, max(400, window.height - 40)) : 860)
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

/// A game's cover at a height, or a gamepad where Steam keeps none.
struct PadCover: View {
    let appid: String
    let height: CGFloat

    var body: some View {
        Group {
            if let image = PadCovers.shared.image(appid) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "gamecontroller").foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: height * 2 / 3, height: height)
        .clipShape(RoundedRectangle(cornerRadius: height / 15))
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
    let isChecked: (Row) -> Bool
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
                        }
                    }
                    .toggleStyle(.checkbox)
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
                Button("Cancel") { onCancel() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("Save") { onSave() }.keyboardShortcut(.defaultAction).disabled(disabled)
            }
        }
        .padding(20)
        .frame(width: frameSize.width, height: frameSize.height)
    }
}
