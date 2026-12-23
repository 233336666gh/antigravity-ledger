import Foundation
import SwiftUI
import AppKit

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
    private(set) var defaultShareIssue: ShareIssue?
    private var triedDefaultShare = false
    private(set) var waitingForDefaultShare = false
    var updateState = UpdateState.idle
    private var downloadTask: Task<Void, Never>?
    private var lastUpdateCheck: Date?
    var hasUpdate: Bool {
        if case .available = updateState { return true }
        return false
    }
    func checkForUpdate(silent: Bool = false) async {
        switch updateState {
        case .checking, .downloading: return
        default: break
        }
        lastUpdateCheck = Date()
        if !silent { updateState = .checking }
        let result = await Updater.check(mode: prefs.proxyMode, port: prefs.proxyPort)
        switch result {
        case .success(let info):
            if let info {
                updateState = .available(info)
            } else if !silent {
                updateState = .upToDate(current: Updater.currentVersion, checkedAt: Date())
            }
        case .failure(let error):
            if !silent {
                updateState = .failed(error)
            }
        }
    }
    func downloadUpdate(_ info: UpdateInfo) async {
        downloadTask?.cancel()
        updateState = .downloading(info, progress: nil)
        let mode = prefs.proxyMode
        let port = prefs.proxyPort
        let onProgress: @Sendable (Double?) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self else { return }
                if case .downloading(let current, _) = self.updateState, current == info {
                    self.updateState = .downloading(current, progress: progress)
                }
            }
        }
        let task = Task { [weak self] in
            let result = await Updater.download(info, mode: mode, port: port, onProgress: onProgress)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch result {
                case .success(let fileURL):
                    self.updateState = .downloaded(info, fileURL: fileURL)
                case .failure(let error):
                    self.updateState = .failed(error)
                }
                self.downloadTask = nil
            }
        }
        downloadTask = task
        await task.value
    }
    func cancelUpdateDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        if case .downloading(let info, _) = updateState {
            updateState = .available(info)
        }
    }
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
            ShareFolder.isDisabled = false
            defaultShareIssue = nil
            waitingForDefaultShare = false
            leftover = nil
        }
        sharing = result
    }
    func openDefaultShareInvite() {
        guard let url = ShareFolder.defaultInviteURL else { return }
        waitingForDefaultShare = true
        ShareFolder.isDisabled = false
        NSWorkspace.shared.open(url)
    }
    func connectDefaultShare(manual: Bool = false) async {
        if !manual {
            guard folder == nil, (!triedDefaultShare || waitingForDefaultShare), !ShareFolder.isDisabled else { return }
        }
        triedDefaultShare = true
        let probe = await exchange.probe(ShareFolder.defaultURL, parent: ShareFolder.iCloudDriveURL)
        switch probe {
        case .success:
            defaultShareIssue = nil
            ShareFolder.isDisabled = false
            await publish(to: ShareFolder(url: ShareFolder.defaultURL), force: true)
            if sharing.active {
                waitingForDefaultShare = false
            } else {
                defaultShareIssue = sharing.issue
            }
        case .failure(let issue):
            defaultShareIssue = issue
            if manual {
                sharing = ShareResult(issue: issue)
            }
        }
    }
    func dismissDefaultShareIssue() {
        defaultShareIssue = nil
        waitingForDefaultShare = false
    }
    func disconnect() async {
        guard !updatingShare, let current = folder else { return }
        updatingShare = true
        folder = nil
        ShareFolder.isDisabled = true
        defaultShareIssue = nil
        waitingForDefaultShare = false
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
        if folder != nil {
            await publish(force:force)
        } else if (!triedDefaultShare || waitingForDefaultShare) && !ShareFolder.isDisabled {
            await connectDefaultShare(manual:false)
        }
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
        if prefs.autoCheckUpdates {
            let updateElapsed = now.timeIntervalSince(lastUpdateCheck ?? .distantPast)
            if updateElapsed > 21600 { Task { await self.checkForUpdate(silent:true) } }
        }
        guard prefs.automatic, prefs.manual == nil, !syncing else { return }
        let elapsed = now.timeIntervalSince(attempt ?? .distantPast)
        let expired = prefs.limits[prefs.key].map { $0.end <= now && (attempt ?? .distantPast) < $0.end } ?? false
        if elapsed > 1800 || expired { Task { await self.sync() } }
    }
}
