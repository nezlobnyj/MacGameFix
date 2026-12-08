// Per-bottle FSR 4 super-resolution and optional ANR frame generation selector.
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct FSR4BottlesSheet: View {
    let root: URL?
    let onSave: ([FSR4.BottleEntry], Data) async throws -> (result: FSR4.ApplyResult, snapshot: Data)
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [FSR4.BottleEntry] = []
    @State private var original = Data()
    @State private var search = ""
    @State private var error = ""
    @State private var loaded = false
    @State private var saving = false
    @State private var anrAvailable = false

    private var filteredIndices: [Int] {
        rows.indices.filter { i in
            search.isEmpty
                || rows[i].name.localizedCaseInsensitiveContains(search)
                || rows[i].path.localizedCaseInsensitiveContains(search)
        }
    }

    private var enabledCount: Int { rows.filter(\.enabled).count }
    private var anrCount: Int { rows.filter { $0.enabled && $0.fgMode != .metalfx }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Configure Bottles for FSR 4").font(.headline)
                Text("Enable FSR 4 per CrossOver bottle and optionally enable ANR frame generation on bottles where extra latency is acceptable (e.g. strategy/RPG).")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .mgfGlassSurface()
            TextField("Search bottles", text: $search).textFieldStyle(.roundedBorder)
            List {
                ForEach(filteredIndices, id: \.self) { index in
                    HStack(alignment: .center, spacing: 12) {
                        Toggle(isOn: $rows[index].enabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rows[index].name)
                                Text(rows[index].path).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle).help(rows[index].path)
                            }
                        }
                        .toggleStyle(.checkbox)
                        Spacer()
                        Picker("Frame Gen", selection: $rows[index].frameGen) {
                            ForEach(FSR4.FrameGen.allCases) { mode in
                                Text(mode.label).tag(mode.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 128)
                        .disabled(!rows[index].enabled || (!anrAvailable && rows[index].fgMode == .metalfx))
                        .help(anrAvailable
                              ? "Frame generation mode for this bottle. Off (MetalFX) keeps lowest latency."
                              : "No valid ANR runtime found in fsr4-native-macos/build (switches back to MetalFX).")
                    }
                    .padding(.vertical, 3)
                }
            }
            .listStyle(.inset)
            .disabled(!loaded || saving)
            .overlay {
                if filteredIndices.isEmpty {
                    Text(rows.isEmpty ? "No CrossOver bottles found." : "No bottles match.")
                        .foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
            Text("Uses D3DMETAL_FRAMEWORK_PATH redirect mode without modifying CrossOver.app. Relaunch a bottle's game after enabling or disabling FSR 4; ANR mode changes apply live.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Disable All") {
                    for i in rows.indices { rows[i].enabled = false }
                }
                .mgfGlassButton()
                .disabled(!loaded || saving || enabledCount == 0)
                Text(anrCount > 0 ? "\(enabledCount) enabled (\(anrCount) with ANR)" : "\(enabledCount) enabled")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                MGFGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("Cancel") { dismiss() }
                            .mgfGlassButton()
                            .keyboardShortcut(.cancelAction)
                            .disabled(saving)
                        Button("Save") { save() }
                            .mgfGlassButton(prominent: true)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!loaded || saving)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 680, height: 520)
        .interactiveDismissDisabled(saving)
        .onAppear {
            let rootURL = root
            Task {
                let hasANR = await Task.detached(priority: .utility) {
                    rootURL.flatMap { FSR4.anrRuntime(root: $0) } != nil
                }.value
                anrAvailable = hasANR
            }
            do {
                original = try FSR4.bottleEntriesData()
                let saved = try FSR4.bottleEntries(in: original)
                var byPath = Dictionary(saved.map { (URL(fileURLWithPath: $0.path).canonicalPath, $0) },
                                        uniquingKeysWith: { a, _ in a })
                for bottle in Libraries.bottles() {
                    let path = bottle.canonicalPath
                    if byPath[path] == nil {
                        byPath[path] = FSR4.BottleEntry(path: path, enabled: false)
                    }
                }
                if let state = try? FSR4.loadState() {
                    for path in state.managedBottles.keys where byPath[path] == nil {
                        byPath[path] = FSR4.BottleEntry(path: path, enabled: false)
                    }
                }
                rows = byPath.values.sorted { ($0.name.lowercased(), $0.path) < ($1.name.lowercased(), $1.path) }
                loaded = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func save() {
        let entries = rows.filter { $0.enabled || $0.fgMode != .metalfx }
        let snapshot = original
        saving = true
        error = ""
        Task {
            do {
                let saved = try await onSave(entries, snapshot)
                original = saved.snapshot
                if saved.result.errors.isEmpty {
                    dismiss()
                } else {
                    self.error = saved.result.errorText
                    saving = false
                }
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}
