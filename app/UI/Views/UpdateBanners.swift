// Top-of-window update and fix-catalog banners.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

struct UpdateBanner: View {
    @ObservedObject var model: Model

    var body: some View {
        let step = model.noticeStep
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
                if model.appWorking, let offer = model.appOffer {
                    ProgressView().controlSize(.small)
                    Text("Downloading MacGameFix \(offer.version)…")
                } else {
                    Text(verbatim: model.noticeLine)
                }
                Spacer()
                MGFGlassGroup(spacing: 8) {
                    if let page = AppUpdate.allowedPage(model.appOffer?.page) {
                        Button("What's New") { NSWorkspace.shared.open(page) }
                            .mgfGlassButton()
                    }
                    switch step {
                    case .relaunch:
                        Button("Relaunch") { model.installAppAndRelaunch() }
                            .mgfGlassButton(prominent: true).disabled(model.busy)
                            .help("Puts the new MacGameFix in this one's place and opens it.")
                    case .update:
                        Button("Update") { model.updateNow() }
                            .mgfGlassButton(prominent: true).disabled(model.busy || model.appWorking)
                            .help("Takes everything that is new: the game fixes, the Wine modules and MacGameFix itself, "
                                  + "which is checked to be signed as this one is and starts when you choose Relaunch.")
                    case .nothing:
                        EmptyView()
                    }
                }
            }
            ForEach(model.whatsNew.prefix(6), id: \.self) { line in
                Text(verbatim: "• " + line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if model.appOffer != nil, let why = model.appCannot {
                Text("\(why) Take the new MacGameFix from its page: What's New.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !model.appError.isEmpty {
                Text(model.appError).font(.caption).foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .mgfGlassSurface(cornerRadius: 12, tint: .accentColor)
    }
}

struct FixesBanner: View {
    @ObservedObject var model: Model

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.tint)
            Text(verbatim: UpdateWords.behind(model.behind.map(\.game.name))).lineLimit(2)
            Spacer()
            Button("Install") { model.apply(install: true, only: model.behind) }
                .mgfGlassButton(prominent: true)
                .disabled(model.busy)
                .help("Installs the newer build of the fix in each of these games, as Install Selected does in Games.")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .mgfGlassSurface(cornerRadius: 12, tint: .accentColor)
    }
}
