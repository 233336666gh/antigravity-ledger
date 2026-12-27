import Foundation
import SwiftUI
import AppKit
import Darwin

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
    var scope = Scope.weekly
    var accountFilter = AccountFilter.all
    var modelFilter: String? = nil
    private(set) var currentAccount: String?
    private(set) var accountEvents = AccountEventIndex.empty
    private(set) var hookInstalled = AccountHook.isInstalled()
    private(set) var hookError: String?
    private var seenCallIDs: Set<String>?
    private var lastObservedAccount: String?
    private var lastObservedAt: Date?
    private let exchange = Exchange()
    private let cloudExchange = CloudExchange()
    private(set) var cloudRoom = CloudRoom.load()
    private(set) var folder = ShareFolder.load()
    var isSharingActive: Bool { cloudRoom != nil || folder != nil }
    private(set) var sharing = ShareResult()
    private(set) var updatingShare = false
    private(set) var leftover: URL?
    private(set) var defaultShareIssue: ShareIssue?
    private var triedDefaultShare = false
    private(set) var waitingForDefaultShare = false
    private(set) var repairedUnsharedDefaultFolder = false
    private var attemptedUnsharedRepair = false
    var updateState = UpdateState.idle
    private var downloadTask: Task<Void, Never>?
    private var lastUpdateCheck: Date?
    var hasUpdate: Bool {
        if case .available = updateState { return true }
        return false
    }
    func checkForUpdate(silent: Bool = false) async {
        switch updateState {
        case .checking, .downloading, .preparing, .readyToRestart: return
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
        let tempZip = info.isReleaseAsset
            ? FileManager.default.temporaryDirectory.appendingPathComponent("ag-ledger-dl-\(UUID().uuidString).zip")
            : nil
        let onProgress: @Sendable (Double?) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self else { return }
                if case .downloading(let current, _) = self.updateState, current == info {
                    self.updateState = .downloading(current, progress: progress)
                }
            }
        }
        let task = Task { [weak self] in
            let result = await Updater.download(info, mode: mode, port: port, toDestination: tempZip, onProgress: onProgress)
            guard !Task.isCancelled else {
                if let tempZip { try? FileManager.default.removeItem(at: tempZip) }
                return
            }
            switch result {
            case .success(let fileURL):
                if info.isReleaseAsset {
                    await MainActor.run { [weak self] in
                        self?.updateState = .preparing(info)
                    }
                    let staged = await Updater.stageUpdateArchive(fileURL)
                    try? FileManager.default.removeItem(at: fileURL)
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        switch staged {
                        case .success(let pair):
                            self.updateState = .readyToRestart(info, stagedAppURL: pair.stagedApp, stagingDir: pair.stagingDir)
                        case .failure(let error):
                            self.updateState = .failed(error)
                        }
                        self.downloadTask = nil
                    }
                } else {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        self.updateState = .downloaded(info, fileURL: fileURL)
                        self.downloadTask = nil
                    }
                }
            case .failure(let error):
                if let tempZip { try? FileManager.default.removeItem(at: tempZip) }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.updateState = .failed(error)
                    self.downloadTask = nil
                }
            }
        }
        downloadTask = task
        await task.value
    }
    func restartAndApplyUpdate() {
        guard case .readyToRestart(let info, let stagedApp, let stagingDir) = updateState else { return }
        updateState = .restarting(info)
        do {
            UserDefaults.standard.synchronize()
            try Updater.applyAndRelaunch(stagedApp: stagedApp, stagingDir: stagingDir)
            NSApplication.shared.terminate(nil)
            // SwiftUI modal sheets can block terminate(nil); ensure the old process exits cleanly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                Darwin.exit(0)
            }
        } catch {
            updateState = .failed(.installFailed(error.localizedDescription))
        }
    }
    func cancelUpdateDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        if case .downloading(let info, _) = updateState {
            updateState = .available(info)
        }
    }
    func syncCloud(force: Bool = false) async {
        guard !updatingShare, let room = cloudRoom else { return }
        updatingShare = true
        defer { updatingShare = false }
        let available = snapshot.error == nil && snapshot.warnings.isEmpty
        let fullReport = Report(snapshot, prefs: prefs, now: now, scope: .all, accountFilter: .all, events: accountEvents)
        let totals = available ? checked.map { SharedTotals(report: fullReport, checked: $0) } : nil
        sharing = await cloudExchange.sync(room, snapshot: totals, force: force, proxyMode: prefs.proxyMode, proxyPort: prefs.proxyPort)
    }
    @discardableResult
    func connectCloud(code: String, endpoint: URL = CloudRoom.defaultEndpoint) async -> Bool {
        guard !updatingShare, let normalized = CloudRoom.normalizeCode(code) else {
            sharing = ShareResult(issue: .invalid)
            return false
        }
        updatingShare = true
        defer { updatingShare = false }
        let room = CloudRoom(endpoint: endpoint, code: normalized)
        let available = snapshot.error == nil && snapshot.warnings.isEmpty
        let fullReport = Report(snapshot, prefs: prefs, now: now, scope: .all, accountFilter: .all, events: accountEvents)
        let totals = available ? checked.map { SharedTotals(report: fullReport, checked: $0) } : nil
        let result = await cloudExchange.sync(room, snapshot: totals, force: true, proxyMode: prefs.proxyMode, proxyPort: prefs.proxyPort)
        sharing = result
        guard result.active else { return false }
        if let oldFolder = folder {
            _ = await exchange.stop(oldFolder)
            folder = nil
            UserDefaults.standard.removeObject(forKey: ShareFolder.settingsKey)
        }
        ShareFolder.isDisabled = true
        defaultShareIssue = nil
        waitingForDefaultShare = false
        repairedUnsharedDefaultFolder = false
        leftover = nil
        cloudRoom = room
        room.save()
        return true
    }
    func publish(to newFolder: ShareFolder? = nil, force: Bool = false) async {
        if newFolder == nil, cloudRoom != nil {
            await syncCloud(force: force)
            return
        }
        guard !updatingShare, let target = newFolder ?? folder else { return }
        updatingShare = true
        defer { updatingShare = false }
        let available = snapshot.error == nil && snapshot.warnings.isEmpty
        let fullReport = Report(snapshot, prefs: prefs, now: now, scope: .all, accountFilter: .all)
        let totals = available ? checked.map { SharedTotals(report:fullReport,checked:$0) } : nil
        let result = await exchange.run(target,snapshot:totals,first:newFolder != nil,force:force)
        if result.active && newFolder != nil {
            if let oldRoom = cloudRoom {
                cloudRoom = nil
                CloudRoom.clear()
                _ = await cloudExchange.disconnect(oldRoom, proxyMode: prefs.proxyMode, proxyPort: prefs.proxyPort)
            }
            folder = target
            target.save()
            ShareFolder.isDisabled = false
            defaultShareIssue = nil
            waitingForDefaultShare = false
            repairedUnsharedDefaultFolder = false
            leftover = nil
        }
        sharing = result
    }
    func switchShareFolder(to newURL: URL) async {
        let target = newURL.standardizedFileURL
        if let old = folder, old.url.standardizedFileURL != target {
            _ = await exchange.stop(old)
            folder = nil
            UserDefaults.standard.removeObject(forKey: ShareFolder.settingsKey)
        }
        ShareFolder.isDisabled = false
        defaultShareIssue = nil
        waitingForDefaultShare = false
        repairedUnsharedDefaultFolder = false
        await publish(to: ShareFolder(url: target), force: true)
        if !sharing.active {
            defaultShareIssue = sharing.issue
        }
    }
    private func repairUnsharedDefaultIfNeeded() async -> Bool {
        guard ShareFolder.defaultInviteURL != nil,
              !waitingForDefaultShare,
              !attemptedUnsharedRepair else { return false }
        let defaultStd = ShareFolder.defaultURL.standardizedFileURL
        if let current = folder, current.url.standardizedFileURL != defaultStd {
            let currentConflict = await exchange.inspectUnsharedICloud(current.url)
            let defaultIsRealShare = await exchange.isSharedICloudFolder(ShareFolder.defaultURL)
            if currentConflict != .none && defaultIsRealShare {
                attemptedUnsharedRepair = true
                await switchShareFolder(to: ShareFolder.defaultURL)
                return true
            }
            return false
        }
        let conflict = await exchange.inspectUnsharedICloud(ShareFolder.defaultURL)
        switch conflict {
        case .none:
            return false
        case .safeToClean:
            attemptedUnsharedRepair = true
            folder = nil
            UserDefaults.standard.removeObject(forKey: ShareFolder.settingsKey)
            ShareFolder.isDisabled = false
            let trashed = await exchange.trashUnsharedFolder(ShareFolder.defaultURL)
            if trashed {
                repairedUnsharedDefaultFolder = true
                defaultShareIssue = .notFound
                sharing = ShareResult()
            } else {
                defaultShareIssue = .notShared
                sharing = ShareResult(issue: .notShared)
            }
            return true
        case .hasOtherFiles:
            attemptedUnsharedRepair = true
            if folder?.url.standardizedFileURL == defaultStd {
                folder = nil
                UserDefaults.standard.removeObject(forKey: ShareFolder.settingsKey)
            }
            defaultShareIssue = .notShared
            sharing = ShareResult(issue: .notShared)
            return true
        }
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
        repairedUnsharedDefaultFolder = false
    }
    func disconnect() async {
        if let room = cloudRoom {
            guard !updatingShare else { return }
            updatingShare = true
            cloudRoom = nil
            CloudRoom.clear()
            let issue = await cloudExchange.disconnect(room, proxyMode: prefs.proxyMode, proxyPort: prefs.proxyPort)
            sharing = ShareResult(issue: issue)
            updatingShare = false
            return
        }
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
    var report: Report { Report(snapshot,prefs:prefs,now:now,scope:scope,accountFilter:accountFilter,modelFilter:modelFilter,events:accountEvents) }
    var analytics: AnalyticsReport { AnalyticsReport(snapshot,prefs:prefs,now:now,scope:scope,accountFilter:accountFilter,modelFilter:modelFilter,events:accountEvents) }
    var availableModels: [String] {
        let grouped = Dictionary(grouping: snapshot.calls) { Rate.key($0.model) }
        return grouped.map { key, calls in (key, Amount(calls, rates: prefs.rates)) }
            .sorted { a, b in
                if a.1.usd != b.1.usd { return a.1.usd > b.1.usd }
                if a.1.count != b.1.count { return a.1.count > b.1.count }
                return a.0 < b.0
            }
            .map(\.0)
    }
    func quotaUsage(for interval: IntervalKind, report: Report) -> QuotaUsage? {
        QuotaUsage(
            limit: prefs.limits[prefs.key(for: interval)],
            interval: interval,
            now: now,
            manualStart: prefs.manualStart(for: interval),
            myAmount: modelFilter == nil ? (interval == .week ? report.weekly : report.fiveHour) : nil,
            partnerUSD: interval == .week ? sharing.partner?.sinceResetUSD : sharing.partner?.fiveHourUSD
        )
    }
    var availableAccounts: [String] {
        var set = Set(prefs.accounts(in: snapshot, events: accountEvents))
        if let current = currentAccount, !current.isEmpty { set.insert(current) }
        return set.sorted()
    }
    var unassignedConversationCount: Int {
        snapshot.conversations.filter { chat in
            chat.calls.contains { prefs.account(for: $0, conversationID: chat.id, events: accountEvents) == nil }
        }.count
    }
    func assignConversation(_ conversationID: String, to account: String?) {
        var next = prefs
        let trimmed = account?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            next.manualAccounts.removeValue(forKey: conversationID)
        } else {
            next.manualAccounts[conversationID] = trimmed
            if !next.knownAccounts.contains(trimmed) { next.knownAccounts.append(trimmed) }
        }
        prefs = next
    }
    func assignUnassignedToCurrent() {
        guard let active = currentAccount?.trimmingCharacters(in: .whitespacesAndNewlines), !active.isEmpty else { return }
        var next = prefs
        var changed = false
        for chat in snapshot.conversations where (next.manualAccounts[chat.id] ?? "").isEmpty {
            if chat.calls.contains(where: { next.account(for: $0, conversationID: chat.id, events: accountEvents) == nil }) {
                next.manualAccounts[chat.id] = active
                changed = true
            }
        }
        if changed {
            if !next.knownAccounts.contains(active) { next.knownAccounts.append(active) }
            prefs = next
        }
    }
    func addAccount(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !prefs.knownAccounts.contains(trimmed) else { return }
        var next = prefs
        next.knownAccounts.append(trimmed)
        prefs = next
    }
    func installAccountHook() {
        do {
            try AccountHook.install()
            hookInstalled = AccountHook.isInstalled()
            hookError = nil
        } catch {
            hookInstalled = AccountHook.isInstalled()
            hookError = error.localizedDescription
        }
    }
    func uninstallAccountHook() {
        do {
            try AccountHook.uninstall()
            hookInstalled = AccountHook.isInstalled()
            hookError = nil
        } catch {
            hookInstalled = AccountHook.isInstalled()
            hookError = error.localizedDescription
        }
    }
    private func recordAccounts(for updated: Snapshot, activeAccount: String?, events: AccountEventIndex, now: Date) {
        var next = prefs
        var changed = false
        let active = activeAccount?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !active.isEmpty {
            if !next.knownAccounts.contains(active) {
                next.knownAccounts.append(active)
                changed = true
            }
            // Strict zero-guess attribution: only attribute calls observed live during
            // an uninterrupted polling window with an unchanged active account.
            if let prev = seenCallIDs,
               let prevAcc = lastObservedAccount, prevAcc == active,
               let prevTime = lastObservedAt, now.timeIntervalSince(prevTime) <= 65 {
                for chat in updated.conversations where (next.manualAccounts[chat.id] ?? "").isEmpty {
                    for call in chat.calls
                    where !prev.contains(call.id)
                        && next.callAccounts[call.id] == nil
                        && call.time >= prevTime && call.time <= now
                        && events.account(for: call, conversationID: chat.id) == nil {
                        next.callAccounts[call.id] = active
                        changed = true
                    }
                }
            }
        }
        seenCallIDs = Set(updated.calls.map(\.id))
        lastObservedAccount = active.isEmpty ? nil : active
        lastObservedAt = now
        if changed { prefs = next }
    }
    func source(for interval: IntervalKind) -> String {
        if prefs.manualStart(for: interval) != nil { return "手动设置" }
        if prefs.start(for: interval, at: now) != nil { return prefs.limits[prefs.key(for: interval)]?.startKind ?? "官方同步" }
        return syncing ? "同步中…" : "待同步"
    }
    var source: String { source(for: prefs.kind) }
    func refresh(force: Bool = true) async {
        guard !loading else { return }
        loading = true
        async let updatedTask = reader.load(force:force)
        async let accountTask = Task.detached(priority:.utility) { AccountReader.currentAccount() }.value
        async let eventsTask = Task.detached(priority:.utility) { AccountEventIndex.load() }.value
        async let hookTask = Task.detached(priority:.utility) { AccountHook.isInstalled() }.value
        let updated = await updatedTask
        let detected = await accountTask
        let events = await eventsTask
        let installed = await hookTask
        currentAccount = detected
        accountEvents = events
        hookInstalled = installed
        snapshot = updated
        now = Date()
        checked = now
        recordAccounts(for: updated, activeAccount: detected, events: events, now: now)
        loading = false
        if cloudRoom != nil {
            await syncCloud(force: force)
            return
        }
        if await repairUnsharedDefaultIfNeeded() { return }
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
        guard prefs.automatic, (prefs.manualWeekly == nil || prefs.manualFiveHour == nil), !syncing else { return }
        let elapsed = now.timeIntervalSince(attempt ?? .distantPast)
        let expired = [IntervalKind.week, .five].contains { interval in
            prefs.manualStart(for: interval) == nil &&
            (prefs.limits[prefs.key(for: interval)].map { $0.end <= now && (attempt ?? .distantPast) < $0.end } ?? false)
        }
        if elapsed > 300 || expired { Task { await self.sync() } }
    }
}
