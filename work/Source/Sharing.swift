import Foundation

/// Four fields only. Currency is always USD, conversion is local to each viewer.
struct SharedTotals: Codable, Equatable, Sendable {
    let todayUSD: Double?
    let sinceResetUSD: Double?
    let totalUSD: Double?
    let updatedAt: Date
    enum CodingKeys: String, CodingKey { case todayUSD, sinceResetUSD, totalUSD, updatedAt }

    init(report: Report, checked: Date) {
        func value(_ amount: Amount?) -> Double? {
            guard let amount, amount.missing == 0 else { return nil }
            return (amount.usd * 1e8).rounded() / 1e8
        }
        todayUSD = value(report.today)
        sinceResetUSD = value(report.cycle)
        totalUSD = value(report.all)
        updatedAt = checked
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy:CodingKeys.self)
        try c.encode(todayUSD,forKey:.todayUSD)
        try c.encode(sinceResetUSD,forKey:.sinceResetUSD)
        try c.encode(totalUSD,forKey:.totalUSD)
        try c.encode(updatedAt,forKey:.updatedAt)
    }
    func sameValues(_ other: Self) -> Bool {
        todayUSD == other.todayUSD && sinceResetUSD == other.sinceResetUSD && totalUSD == other.totalUSD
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
              [t.todayUSD,t.sinceResetUSD,t.totalUSD].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 1e12 }) else { throw ShareIssue.invalid }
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
    case folder, crowded, invalid, download, write, remove, local, notDedicated
    var message: String {
        switch self {
        case .folder: "无法访问文件夹，请检查云盘和文件夹权限。"
        case .crowded: "发现多份对方摘要，已暂停写入。请使用仅供两人共享的文件夹。"
        case .invalid: "摘要格式异常，请检查共享文件。"
        case .download: "正在等待云盘下载对方的摘要。"
        case .write: "无法写入，请确认双方都拥有编辑权限。"
        case .remove: "已停止更新，但未能移除原摘要。请在共享文件夹中手动移除。"
        case .local: "本机记录暂时不可用，已暂停发布。"
        case .notDedicated: "请使用空文件夹，或只含另一位账本摘要的专用文件夹。"
        }
    }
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
    private func validate(_ url: URL) throws {
        let attrs = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.isUbiquitousItemKey,.ubiquitousItemDownloadingStatusKey])
        if attrs.isUbiquitousItem == true && attrs.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? fm.startDownloadingUbiquitousItem(at:url)
            throw ShareIssue.download
        }
        guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, let length = attrs.fileSize, length <= 4096 else { throw ShareIssue.invalid }
    }
    func run(_ folder: ShareFolder, snapshot: SharedTotals?, first: Bool = false, force: Bool = false) -> ShareResult {
        var result = ShareResult()
        guard !stopped.contains(folder.member) else { return result }
        do {
            let attrs = try folder.url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard attrs.isDirectory == true, attrs.isSymbolicLink != true else { throw ShareIssue.folder }
            let entries = try fm.contentsOfDirectory(at:folder.url,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
            let peers = entries.filter { isLedger($0) && $0.lastPathComponent != folder.filename }
            guard peers.count <= 1 else { throw ShareIssue.crowded }
            if first && entries.contains(where:{ !isLedger($0) }) { throw ShareIssue.notDedicated }
            if let peer = peers.first {
                do {
                    try validate(peer)
                    result.partner = try SharedTotals.decode(Data(contentsOf:peer))
                } catch let issue as ShareIssue { result.issue = issue }
                catch { result.issue = .invalid }
            }
            if result.issue == .invalid && first { return result }
            guard let snapshot else { throw ShareIssue.local }
            var previous: SharedTotals?
            if entries.contains(where:{ $0.lastPathComponent == folder.filename }) {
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
        } catch let issue as ShareIssue { result.issue = issue }
        catch { result.issue = .folder }
        return result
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
