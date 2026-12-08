// Steam Non-Steam shortcut artwork & metadata populator sheet.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct SteamArtworkSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var shortcuts: [SteamArtwork.Shortcut] = []
    @State private var selectedGridId: UInt32?
    @State private var searchQuery = ""
    @State private var matches: [SteamArtwork.StoreMatch] = []
    @State private var searching = false
    @State private var applying = false
    @State private var statusText = ""
    @State private var errorText = ""

    private var selectedShortcut: SteamArtwork.Shortcut? {
        guard let id = selectedGridId else { return nil }
        return shortcuts.first { $0.gridId == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Steam Artwork for Non-Steam Games").font(.headline)
                    Text("Match a Non-Steam shortcut against Steam's public Store catalog and populate its library tile, header, hero banner, and logo in Steam's grid folder.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .mgfGlassButton(prominent: true)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            .mgfGlassSurface()

            if shortcuts.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled").font(.largeTitle).foregroundStyle(.tertiary)
                    Text("No Non-Steam shortcuts found in Steam's shortcuts.vdf.").foregroundStyle(.secondary)
                    Text("Add a game in Steam (Games › Add a Non-Steam Game…), then refresh here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(shortcuts, id: \.gridId, selection: $selectedGridId) { sc in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sc.appname).lineLimit(1)
                            Text(sc.exe).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        .tag(sc.gridId)
                    }
                    .frame(minWidth: 210, maxWidth: 260)

                    VStack(alignment: .leading, spacing: 10) {
                        if let sc = selectedShortcut {
                            HStack(spacing: 8) {
                                TextField("Search Steam Store", text: $searchQuery)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { runSearch() }
                                Button(searching ? "Searching…" : "Search") { runSearch() }
                                    .mgfGlassButton()
                                    .disabled(searching || searchQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                            if matches.isEmpty {
                                Text(searching ? "Searching Steam Store…" : "Search for the game title above, then click Apply Artwork on a match.")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                            } else {
                                List(matches, id: \.appID) { match in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(match.name).font(.callout)
                                            Text("Steam App ID \(match.appID)").font(.caption2).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button(applying ? "Applying…" : "Apply Artwork") {
                                            applyArtwork(shortcut: sc, match: match)
                                        }
                                        .mgfGlassButton(prominent: true)
                                        .controlSize(.small)
                                        .disabled(applying)
                                    }
                                }
                            }
                        } else {
                            Text("Select a Non-Steam shortcut on the left.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .padding(.leading, 8)
                }
            }

            if !statusText.isEmpty {
                Text(statusText).font(.caption).foregroundStyle(.green)
            }
            if !errorText.isEmpty {
                Text(errorText).font(.caption).foregroundStyle(.red)
            }
        }
        .padding(16)
        .frame(width: 680, height: 440)
        .onAppear { reloadShortcuts() }
        .onChange(of: selectedGridId) { _, _ in
            matches = []
            statusText = ""
            errorText = ""
            if let sc = selectedShortcut {
                searchQuery = sc.appname
                runSearch()
            }
        }
    }

    private func reloadShortcuts() {
        Task {
            let found = await Task.detached(priority: .utility) { SteamArtwork.shortcuts() }.value
            shortcuts = found
            if selectedGridId == nil, let first = found.first {
                selectedGridId = first.gridId
                searchQuery = first.appname
                runSearch()
            }
        }
    }

    private func runSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searching = true
        errorText = ""
        Task {
            do {
                matches = try await SteamArtwork.searchStore(query: q)
            } catch {
                errorText = error.localizedDescription
            }
            searching = false
        }
    }

    private func applyArtwork(shortcut: SteamArtwork.Shortcut, match: SteamArtwork.StoreMatch) {
        applying = true
        statusText = ""
        errorText = ""
        Task {
            do {
                let res = try await SteamArtwork.populateArtwork(for: shortcut, steamAppID: match.appID)
                _ = try? await SteamArtwork.fetchDetails(appID: match.appID)
                let names = res.written.keys.map(\.rawValue).sorted().joined(separator: ", ")
                statusText = "Saved artwork for \(shortcut.appname) (\(names)). Restart Steam to see updates in your library."
            } catch {
                errorText = error.localizedDescription
            }
            applying = false
        }
    }
}
