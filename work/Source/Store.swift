import Foundation
import SwiftUI

@MainActor @Observable final class Store {
    private let reader = LocalReader()
    var snapshot = Snapshot()
    var prefs = Preferences.load() { didSet { prefs.save() } }
    var now = Date()
    var checked: Date?
    var syncing = false
    var loading = false
    var syncError: QuotaIssue?
    private var attempt: Date?
    var scope = Scope.all
    private let exchange = Exchange()
    private(set) var folder = ShareFolder.load()
    private(set) var sharing = ShareResult()
    private(set) var updatingShare = false
    private(set) var leftover: URL?
    func publish(to newFolder: ShareFolder? = nil, force: Bool = false) async {
        guard !updatingShare, let target = newFolder ?? folder else { return }
        updatingShare = true
        defer { updatingShare = false }
        let available = snapshot.error == nil && snapshot.warnings.isEmpty
        let totals = available ? checked.map { SharedTotals(report:report,checked:$0) } : nil
        let result = await exchange.run(target,snapshot:totals,first:newFolder != nil,force:force)
        if result.active && newFolder != nil {
            folder = target
            target.save()
            leftover = nil
        }
        sharing = result
    }
    func disconnect() async {
        guard !updatingShare, let current = folder else { return }
        updatingShare = true
        folder = nil
        UserDefaults.standard.removeObject(forKey:ShareFolder.settingsKey)
        let issue = await exchange.stop(current)
        if issue != nil { leftover = current.file }
        sharing = ShareResult(issue:issue)
        updatingShare = false
    }
    var report: Report { Report(snapshot,prefs:prefs,now:now,scope:scope) }
    var source: String {
        if prefs.manual != nil { return "手动设置" }
        if prefs.start(at:now) != nil { return prefs.limits[prefs.key]?.startKind ?? "官方同步" }
        return syncing ? "同步中…" : "待同步"
    }
    func refresh(force: Bool = true) async {
        guard !loading else { return }
        loading = true
        let updated = await reader.load(force:force)
        snapshot = updated
        now = Date()
        checked = now
        loading = false
        await publish(force:force)
    }
    func sync() async {
        guard !syncing else { return }
        syncing = true; attempt = Date()
        let result = await QuotaClient.fetch()
        now = Date()
        switch result {
        case .success(let limits):
            var next = prefs
            next.limits = next.limits.filter { $0.value.startKind != "官方同步" && $0.value.end > now }
            next.limits.merge(limits) { _,fresh in fresh }
            next.lastSync = now
            prefs = next
            syncError = nil
        case .failure(let issue):
            syncError = issue
        }
        syncing = false
        if case .success = result { await publish() }
    }
    func tick() async {
        await refresh(force:false)
        guard prefs.automatic, prefs.manual == nil, !syncing else { return }
        let elapsed = now.timeIntervalSince(attempt ?? .distantPast)
        let expired = prefs.limits[prefs.key].map { $0.end <= now && (attempt ?? .distantPast) < $0.end } ?? false
        if elapsed > 1800 || expired { Task { await self.sync() } }
    }
}
