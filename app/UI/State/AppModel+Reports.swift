// Report tab and fix-report generation.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation

extension Model {
    func scanProbe() { scan() }

    func updateProbeGames(entries: [LibraryEntry], probeGames: [ProbeGame]) {
        self.probeGames = probeGames
        let patches = Dictionary(hits.map { ($0.id, $0.game.name) }, uniquingKeysWith: { a, _ in a })
        probeFixes = Dictionary(zip(entries, probeGames).compactMap { entry, game in
            entry.hitID.flatMap { patches[$0] }.map { (game.id, $0) }
        }, uniquingKeysWith: { a, _ in a })
    }

    func probeReport(_ game: ProbeGame, symptom: ProbeSymptom, findings: ProbeFindings) {
        let engines = engineRows.map { ("\($0.target.name) — \($0.part.short)", $0.target.build, engineStateLine($0)) }
        let log = (try? String(contentsOf: PadStore.log, encoding: .utf8)) ?? ""
        let padLines = log.split(separator: "\n").map(String.init).filter { $0.contains(" game=\(game.appid) ") }
        let text = Probe.report(game, symptom: symptom.rawValue, findings: findings, fix: probeFixes[game.id],
                                engines: engines, padLines: padLines)
        guard saveReport(text, as: "MacGameFix game report", for: game.name) else { return }
        if let link = Issue.new(template: "game-report.yml",
                                ["title": "[Game] \(game.name)",
                                 "game": "\(game.name) (\(LocalGames.identityLabel(game.appid)))",
                                 "what": symptom.rawValue + ". "]) {
            NSWorkspace.shared.open(link)
        }
    }

    func fixReportHit(_ kind: FixReport.Kind, for explicitHit: Hit? = nil) -> Hit? {
        if let explicitHit {
            return FixReport.target([explicitHit], kind: kind)
        }
        return FixReport.target(selected, kind: kind)
    }

    func fixReport(_ kind: FixReport.Kind, hit explicitHit: Hit? = nil) {
        guard !busy, let hit = fixReportHit(kind, for: explicitHit) else { return }
        busy = true
        status = "Making \(hit.game.name)'s fix report…"
        let session = FixReport.session(log, game: hit.game.name, folder: hit.folder)
        let engines = engineRows.map { ("\($0.target.name) — \($0.part.short)", $0.target.build, engineStateLine($0)) }
        let catalog = resources
        Task {
            let made = await FixReport.make(hit, kind: kind, catalog: catalog, session: session, engines: engines)
            busy = false
            status = ""
            if let why = FixReport.refusal(hit.game.name, state: made.state, kind: kind) {
                if let i = hits.firstIndex(where: { $0.id == hit.id }) {
                    hits[i].state = made.state
                    if !hits[i].selectable { hits[i].selected = false }
                }
                status = why
                return
            }
            guard saveReport(made.text, as: kind.file, for: hit.game.name) else { return }
            if let link = made.issue { NSWorkspace.shared.open(link) }
        }
    }
}
