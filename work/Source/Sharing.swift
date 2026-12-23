import Foundation

/// Currency is always USD, conversion is local to each viewer.
/// `fiveHourUSD` is optional for backwards compatibility with older 4-field peers.
struct SharedTotals: Codable, Equatable, Sendable {
    let todayUSD: Double?
    let sinceResetUSD: Double?
    let fiveHourUSD: Double?
    let totalUSD: Double?
    let updatedAt: Date
    enum CodingKeys: String, CodingKey { case todayUSD, sinceResetUSD, fiveHourUSD, totalUSD, updatedAt }

    init(report: Report, checked: Date) {
        func value(_ amount: Amount?) -> Double? {
            guard let amount, amount.missing == 0 else { return nil }
            return (amount.usd * 1e8).rounded() / 1e8
        }
        todayUSD = value(report.today)
        sinceResetUSD = value(report.weekly)
        fiveHourUSD = value(report.fiveHour)
        totalUSD = value(report.all)
        updatedAt = checked
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        todayUSD = try c.decodeIfPresent(Double.self, forKey: .todayUSD)
        sinceResetUSD = try c.decodeIfPresent(Double.self, forKey: .sinceResetUSD)
        fiveHourUSD = try c.decodeIfPresent(Double.self, forKey: .fiveHourUSD)
        totalUSD = try c.decodeIfPresent(Double.self, forKey: .totalUSD)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy:CodingKeys.self)
        try c.encode(todayUSD,forKey:.todayUSD)
        try c.encode(sinceResetUSD,forKey:.sinceResetUSD)
        try c.encode(fiveHourUSD,forKey:.fiveHourUSD)
        try c.encode(totalUSD,forKey:.totalUSD)
        try c.encode(updatedAt,forKey:.updatedAt)
    }
    func sameValues(_ other: Self) -> Bool {
        todayUSD == other.todayUSD && sinceResetUSD == other.sinceResetUSD && fiveHourUSD == other.fiveHourUSD && totalUSD == other.totalUSD
    }
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        return try encoder.encode(self)
    }
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 4096 else { throw ShareIssue.invalid }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let t = try decoder.decode(Self.self,from:data)
        guard t.updatedAt >= Date(timeIntervalSince1970:946684800),
              t.updatedAt <= Date().addingTimeInterval(300),
              [t.todayUSD,t.sinceResetUSD,t.fiveHourUSD,t.totalUSD].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1e12 }) else { throw ShareIssue.invalid }
        return t
    }
}

struct ShareFolder: Codable, Equatable, Sendable {
    let url: URL
    let member: UUID
    init(url: URL, member: UUID = UUID()) {
        self.url = url.standardizedFileURL
        self.member = member
    }
    var filename: String { "AG-Ledger-" + member.uuidString + ".json" }
    var file: URL { url.appendingPathComponent(filename) }
    static let settingsKey = "ledger.sharing.v1"
    static let defaultFolderName = "antigravity 统计"
    static let disabledKey = "ledger.sharing.disabled.v1"
    static var iCloudDriveURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
    }
    static var defaultURL: URL {
        iCloudDriveURL.appendingPathComponent(defaultFolderName, isDirectory: true)
    }
    static var isDisabled: Bool {
        get { UserDefaults.standard.bool(forKey: disabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: disabledKey) }
    }
    static func parseInviteURL(_ raw: String?) -> URL? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return url
    }
    static let inviteCacheKey = "ledger.sharing.invite.v1"
    static var defaultInviteURL: URL? {
        if let raw = Bundle.main.infoDictionary?["LedgerDefaultShareURL"] as? String,
           let url = parseInviteURL(raw) {
            UserDefaults.standard.set(url.absoluteString, forKey: inviteCacheKey)
            return url
        }
        return parseInviteURL(UserDefaults.standard.string(forKey: inviteCacheKey))
    }
    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data,forKey:Self.settingsKey) }
    }
    static func load() -> Self? {
        guard let data = UserDefaults.standard.data(forKey:settingsKey),let decoded = try? JSONDecoder().decode(Self.self,from:data),
              decoded.url.isFileURL else { return nil }
        return decoded
    }
}

enum ShareIssue: Error, Sendable, Equatable {
    case folder, permission, notFound, notShared, crowded, invalid, download, write, remove, local, notDedicated, cloud
    var message: String {
        switch self {
        case .folder: "无法访问文件夹，请检查云盘和文件夹权限。"
        case .permission: "无法访问共享目录「antigravity 统计」，请检查是否尚未授予本应用访问 iCloud 云盘/文件夹的权限。"
        case .notFound: "未找到默认目录「iCloud 云盘/antigravity 统计」或无法访问，请确认是否已加入共享、开启 iCloud 同步，或检查是否尚未授予访问权限。"
        case .notShared: "当前 iCloud 中的「antigravity 统计」是未共享的本地文件夹（仅本机可见）。如含其他文件请先移走或改名，再重新加入共享。"
        case .crowded: "发现多份对方摘要，已暂停写入。请使用仅供两人共享的房间或文件夹。"
        case .invalid: "摘要格式异常，请检查共享文件。"
        case .download: "正在等待云盘下载对方的摘要。"
        case .write: "无法写入，请确认双方都拥有编辑权限。"
        case .remove: "已停止更新，但未能移除原摘要。请在共享文件夹中手动移除。"
        case .local: "本机记录暂时不可用，已暂停发布。"
        case .notDedicated: "请使用空文件夹，或只含另一位账本摘要的专用文件夹。"
        case .cloud: "云同步暂时不可用，请检查网络或代理设置。"
        }
    }
    static func from(_ error: Error, depth: Int = 0) -> ShareIssue {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            if ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError {
                return .permission
            }
            if ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError {
                return .notFound
            }
        } else if ns.domain == NSPOSIXErrorDomain {
            if ns.code == Int(EPERM) || ns.code == Int(EACCES) {
                return .permission
            }
            if ns.code == Int(ENOENT) {
                return .notFound
            }
        }
        if depth < 4, let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return from(underlying, depth: depth + 1)
        }
        return .folder
    }
}

enum UnsharedConflict: Equatable, Sendable {
    case none, safeToClean, hasOtherFiles
}

struct ShareResult: Sendable {
    var partner: SharedTotals?
    var issue: ShareIssue?
    var written: Date?
    var active = false
}

actor Exchange {
    private var stopped = Set<UUID>()
    private let fm = FileManager.default

    private func isLedger(_ file: URL) -> Bool {
        let name = file.deletingPathExtension().lastPathComponent
        return file.pathExtension == "json" && name.hasPrefix("AG-Ledger-") && UUID(uuidString:String(name.dropFirst(10))) != nil
    }
    static func isLedgerPlaceholder(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        let prefix = ".AG-Ledger-"
        let suffix = ".json.icloud"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
        let start = name.index(name.startIndex, offsetBy: prefix.count)
        let end = name.index(name.endIndex, offsetBy: -suffix.count)
        guard start < end else { return false }
        return UUID(uuidString: String(name[start..<end])) != nil
    }
    static func ledgerPeerKey(_ file: URL) -> String? {
        let name = file.lastPathComponent
        if file.pathExtension == "json" {
            let stem = file.deletingPathExtension().lastPathComponent
            if stem.hasPrefix("AG-Ledger-"), UUID(uuidString: String(stem.dropFirst(10))) != nil {
                return name
            }
        }
        if isLedgerPlaceholder(file) {
            let start = name.index(after: name.startIndex)
            let end = name.index(name.endIndex, offsetBy: -".icloud".count)
            return String(name[start..<end])
        }
        return nil
    }
    func isSharedICloudFolder(_ url: URL) -> Bool {
        guard let attrs = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemIsSharedKey]) else {
            return false
        }
        return attrs.isDirectory == true && attrs.isSymbolicLink != true && attrs.isUbiquitousItem == true && attrs.ubiquitousItemIsShared == true
    }
    private func validate(_ url: URL) throws {
        let attrs = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey])
        if attrs.isUbiquitousItem == true && attrs.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? fm.startDownloadingUbiquitousItem(at:url)
            throw ShareIssue.download
        }
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, let length = attrs.fileSize, length <= 4096 else { throw ShareIssue.invalid }
    }
    static func classifyUnshared(isUbiquitous: Bool?, isShared: Bool?, entries: [URL], isLedger: (URL) -> Bool) -> UnsharedConflict {
        guard isUbiquitous == true && isShared == false else { return .none }
        return entries.allSatisfy(isLedger) ? .safeToClean : .hasOtherFiles
    }
    func inspectUnsharedICloud(_ url: URL) -> UnsharedConflict {
        guard let attrs = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemIsSharedKey]),
              attrs.isDirectory == true, attrs.isSymbolicLink != true,
              attrs.isUbiquitousItem == true, attrs.ubiquitousItemIsShared == false else {
            return .none
        }
        guard let entries = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return .hasOtherFiles
        }
        return Self.classifyUnshared(isUbiquitous: attrs.isUbiquitousItem, isShared: attrs.ubiquitousItemIsShared, entries: entries, isLedger: isLedger)
    }
    func trashUnsharedFolder(_ url: URL) -> Bool {
        guard inspectUnsharedICloud(url) == .safeToClean else { return false }
        do {
            try fm.trashItem(at: url, resultingItemURL: nil)
            return true
        } catch {
            return false
        }
    }
    func run(_ folder: ShareFolder, snapshot: SharedTotals?, first: Bool = false, force: Bool = false) -> ShareResult {
        var result = ShareResult()
        guard !stopped.contains(folder.member) else { return result }
        do {
            let attrs = try folder.url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isUbiquitousItemKey,.ubiquitousItemIsSharedKey])
            guard attrs.isDirectory == true, attrs.isSymbolicLink != true else { throw ShareIssue.folder }
            let rawEntries = try fm.contentsOfDirectory(at:folder.url,includingPropertiesForKeys:nil,options:[])
            let entries = rawEntries.filter { entry in
                let name = entry.lastPathComponent
                if name.hasPrefix(".") { return Self.isLedgerPlaceholder(entry) }
                return true
            }
            let peers = entries.filter { entry in
                guard let key = Self.ledgerPeerKey(entry) else { return false }
                return key != folder.filename
            }
            guard peers.count <= 1 else { throw ShareIssue.crowded }
            if first && entries.contains(where:{ Self.ledgerPeerKey($0) == nil }) { throw ShareIssue.notDedicated }
            if let peer = peers.first {
                if Self.isLedgerPlaceholder(peer) {
                    try? fm.startDownloadingUbiquitousItem(at: peer)
                    result.issue = .download
                } else {
                    do {
                        try validate(peer)
                        result.partner = try SharedTotals.decode(Data(contentsOf:peer))
                    } catch let issue as ShareIssue { result.issue = issue }
                    catch { result.issue = .invalid }
                }
            }
            if result.issue == .invalid && first { return result }
            guard let snapshot else { throw ShareIssue.local }
            var previous: SharedTotals?
            if entries.contains(where:{ $0.lastPathComponent == folder.filename && !Self.isLedgerPlaceholder($0) }) {
                try validate(folder.file)
                previous = try SharedTotals.decode(Data(contentsOf:folder.file))
            }
            // Write on changes and every five minutes as a liveness signal.
            if let previous, !force, previous.sameValues(snapshot),
               Calendar.current.isDate(previous.updatedAt,inSameDayAs:snapshot.updatedAt),
               snapshot.updatedAt.timeIntervalSince(previous.updatedAt) < 300 {
                result.written = previous.updatedAt
            } else {
                do { try snapshot.encoded().write(to:folder.file,options:.atomic) }
                catch { throw ShareIssue.write }
                result.written = snapshot.updatedAt
            }
            result.active = true
            if result.issue == nil && result.partner == nil && attrs.isUbiquitousItem == true && attrs.ubiquitousItemIsShared == false {
                result.issue = .notShared
            }
        } catch let issue as ShareIssue { result.issue = issue }
        catch { result.issue = ShareIssue.from(error) }
        return result
    }
    func probe(_ url: URL, parent: URL? = nil) -> Result<Void, ShareIssue> {
        do {
            let attrs = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attrs.isDirectory == true, attrs.isSymbolicLink != true else { return .failure(.folder) }
            _ = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            return .success(())
        } catch let issue as ShareIssue {
            return .failure(issue)
        } catch {
            let issue = ShareIssue.from(error)
            if issue == .permission { return .failure(.permission) }
            if issue == .notFound {
                let base = parent ?? url.deletingLastPathComponent()
                do {
                    _ = try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                } catch {
                    if ShareIssue.from(error) == .permission { return .failure(.permission) }
                }
                return .failure(.notFound)
            }
            return .failure(issue)
        }
    }
    func stop(_ folder: ShareFolder) -> ShareIssue? {
        stopped.insert(folder.member)
        do {
            let attrs = try folder.url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard attrs.isDirectory == true && attrs.isSymbolicLink != true else { return .remove }
            if fm.fileExists(atPath:folder.file.path) {
                try validate(folder.file)
                _ = try SharedTotals.decode(Data(contentsOf:folder.file))
                try fm.removeItem(at:folder.file)
            }
            return nil
        } catch { return .remove }
    }
}

struct CloudRoom: Codable, Equatable, Sendable {
    let endpoint: URL
    let code: String
    let member: UUID
    init(endpoint: URL = Self.defaultEndpoint, code: String, member: UUID = UUID()) {
        self.endpoint = endpoint
        self.code = code
        self.member = member
    }
    static let settingsKey = "ledger.cloud.room.v1"
    static let defaultEndpoint = URL(string: "https://antigravity-ledger-sync.vercel.app/api/sync")!
    static func normalizeCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (12...64).contains(trimmed.count) else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        guard trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }
    static func generateCode() -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var rng = SystemRandomNumberGenerator()
        var groups: [String] = []
        for _ in 0..<4 {
            var s = ""
            for _ in 0..<4 {
                s.append(alphabet[Int.random(in: 0..<alphabet.count, using: &rng)])
            }
            groups.append(s)
        }
        return "ag-" + groups.joined(separator: "-")
    }
    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.settingsKey)
        }
    }
    static func load(_ defaults: UserDefaults = .standard) -> Self? {
        guard let data = defaults.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              let scheme = decoded.endpoint.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              normalizeCode(decoded.code) != nil else { return nil }
        return decoded
    }
    static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: settingsKey)
    }
}

actor CloudExchange {
    private struct SyncRequestBody: Encodable {
        let member: String
        let totals: SharedTotals?
        let force: Bool
    }
    private struct SyncResponseBody: Decodable {
        let ok: Bool
        let partner: SharedTotals?
        let written: Date?
    }
    func sync(_ room: CloudRoom, snapshot: SharedTotals?, force: Bool, proxyMode: ProxyMode, proxyPort: Int?) async -> ShareResult {
        let session: URLSession
        do {
            session = try Updater.makeSession(mode: proxyMode, port: proxyPort, timeout: 15)
        } catch {
            return ShareResult(issue: .cloud)
        }
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: room.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(room.code, forHTTPHeaderField: "x-room-code")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let body = try? encoder.encode(SyncRequestBody(member: room.member.uuidString, totals: snapshot, force: force)) else {
            return ShareResult(issue: .local)
        }
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return ShareResult(issue: .cloud) }
            if http.statusCode == 409 { return ShareResult(issue: .crowded) }
            guard http.statusCode == 200 else { return ShareResult(issue: .cloud) }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(SyncResponseBody.self, from: data)
            return ShareResult(partner: decoded.partner, issue: nil, written: decoded.written, active: decoded.ok)
        } catch {
            return ShareResult(issue: .cloud)
        }
    }
    func disconnect(_ room: CloudRoom, proxyMode: ProxyMode, proxyPort: Int?) async -> ShareIssue? {
        let session: URLSession
        do {
            session = try Updater.makeSession(mode: proxyMode, port: proxyPort, timeout: 10)
        } catch {
            return .remove
        }
        defer { session.invalidateAndCancel() }
        var comps = URLComponents(url: room.endpoint, resolvingAgainstBaseURL: false)
        comps?.queryItems = [URLQueryItem(name: "member", value: room.member.uuidString)]
        guard let url = comps?.url else { return .remove }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(room.code, forHTTPHeaderField: "x-room-code")
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return .remove }
            return nil
        } catch {
            return .remove
        }
    }
}
