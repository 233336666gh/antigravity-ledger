import Foundation
import CFNetwork

enum UpdateError: Error, Equatable, Sendable {
    case invalidPort
    case invalidResponse
    case rateLimited
    case network(String)
    case downloadFailed(String)

    var message: String {
        switch self {
        case .invalidPort:
            return "代理端口无效，请输入 1 到 65535 之间的整数。"
        case .invalidResponse:
            return "无法解析 GitHub 返回的版本信息。"
        case .rateLimited:
            return "GitHub 请求过于频繁，请稍后重试或设置代理。"
        case .network(let detail):
            return "连接 GitHub 失败：\(detail)"
        case .downloadFailed(let detail):
            return "下载更新失败：\(detail)"
        }
    }
}

struct AppVersion: Comparable, Equatable, Sendable {
    let parts: [Int]
    let raw: String

    init(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        raw = cleaned
        var stripped = cleaned
        if stripped.hasPrefix("v") || stripped.hasPrefix("V") {
            stripped.removeFirst()
        }
        let main = stripped.split(separator: "-", maxSplits: 1).first.map(String.init) ?? stripped
        let nums = main.split(separator: ".").compactMap { Int($0) }
        parts = nums.isEmpty ? [0] : nums
    }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        for i in 0..<count {
            let a = i < lhs.parts.count ? lhs.parts[i] : 0
            let b = i < rhs.parts.count ? rhs.parts[i] : 0
            if a != b { return false }
        }
        return true
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        for i in 0..<count {
            let a = i < lhs.parts.count ? lhs.parts[i] : 0
            let b = i < rhs.parts.count ? rhs.parts[i] : 0
            if a != b { return a < b }
        }
        return false
    }
}

struct UpdateInfo: Equatable, Sendable {
    let version: String
    let build: String?
    let notes: String
    let pageURL: URL
    let downloadURL: URL
    let assetName: String
    let assetSize: Int64?
    let isReleaseAsset: Bool
}

enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(current: String, checkedAt: Date)
    case available(UpdateInfo)
    case downloading(UpdateInfo, progress: Double?)
    case downloaded(UpdateInfo, fileURL: URL)
    case failed(UpdateError)
}

enum Updater {
    static let repo = "233336666gh/antigravity-ledger"
    static let repoURL = URL(string: "https://github.com/\(repo)")!
    static let releasesURL = URL(string: "https://github.com/\(repo)/releases")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    static let rawInfoPlistURL = URL(string: "https://raw.githubusercontent.com/\(repo)/main/work/Info.plist")!
    static let sourceZipURL = URL(string: "https://github.com/\(repo)/archive/refs/heads/main.zip")!

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2"
    }

    static var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "4"
    }

    static func proxyDictionary(mode: ProxyMode, port: Int?) throws -> [AnyHashable: Any]? {
        switch mode {
        case .system:
            return nil
        case .manual:
            guard let port, (1...65535).contains(port) else { throw UpdateError.invalidPort }
            return [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPPort as String: port,
                kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort as String: port,
            ]
        }
    }

    static func makeSession(mode: ProxyMode, port: Int?, timeout: TimeInterval = 20) throws -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 120)
        config.httpAdditionalHeaders = ["User-Agent": "Antigravity-Ledger/\(currentVersion)"]
        if let dict = try proxyDictionary(mode: mode, port: port) {
            config.connectionProxyDictionary = dict
        }
        return URLSession(configuration: config)
    }

    static func parseRelease(_ data: Data) throws -> UpdateInfo {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let html = obj["html_url"] as? String,
              let pageURL = URL(string: html) else {
            throw UpdateError.invalidResponse
        }
        let body = (obj["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        let assets = obj["assets"] as? [[String: Any]] ?? []
        let preferred = assets.first {
            guard let name = $0["name"] as? String else { return false }
            return name.lowercased().hasSuffix(".zip")
        } ?? assets.first {
            guard let name = $0["name"] as? String else { return false }
            return name.lowercased().hasSuffix(".dmg")
        }
        if let asset = preferred,
           let urlString = asset["browser_download_url"] as? String,
           let url = URL(string: urlString),
           let name = asset["name"] as? String {
            let size = (asset["size"] as? NSNumber)?.int64Value
            return UpdateInfo(
                version: version,
                build: nil,
                notes: body,
                pageURL: pageURL,
                downloadURL: url,
                assetName: name,
                assetSize: size,
                isReleaseAsset: true
            )
        }
        let zipURL = (obj["zipball_url"] as? String).flatMap(URL.init(string:)) ?? sourceZipURL
        return UpdateInfo(
            version: version,
            build: nil,
            notes: body,
            pageURL: pageURL,
            downloadURL: zipURL,
            assetName: "antigravity-ledger-\(version).zip",
            assetSize: nil,
            isReleaseAsset: false
        )
    }

    static func parseInfoPlist(_ data: Data) throws -> UpdateInfo {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String else {
            throw UpdateError.invalidResponse
        }
        let build = plist["CFBundleVersion"] as? String
        return UpdateInfo(
            version: version,
            build: build,
            notes: "仓库暂未发布安装包 Release，可下载最新源码包。",
            pageURL: repoURL,
            downloadURL: sourceZipURL,
            assetName: "antigravity-ledger-\(version)-source.zip",
            assetSize: nil,
            isReleaseAsset: false
        )
    }

    static func isNewer(remote: UpdateInfo, current: String = currentVersion, currentBuild: String? = currentBuild) -> Bool {
        let rv = AppVersion(remote.version)
        let cv = AppVersion(current)
        if rv != cv { return rv > cv }
        if let rb = remote.build.flatMap(Int.init), let cb = currentBuild.flatMap(Int.init) {
            return rb > cb
        }
        return false
    }

    static func check(mode: ProxyMode, port: Int?, current: String = currentVersion, currentBuild: String? = currentBuild) async -> Result<UpdateInfo?, UpdateError> {
        let session: URLSession
        do {
            session = try makeSession(mode: mode, port: port, timeout: 15)
        } catch let error as UpdateError {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
        defer { session.invalidateAndCancel() }

        do {
            var request = URLRequest(url: latestReleaseAPI)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
            if http.statusCode == 200 {
                let info = try parseRelease(data)
                return .success(isNewer(remote: info, current: current, currentBuild: currentBuild) ? info : nil)
            }
            if http.statusCode == 403 || http.statusCode == 429 {
                // Fall back to raw Info.plist when the unauthenticated API rate limit is hit.
                return await checkFromRawPlist(session: session, current: current, currentBuild: currentBuild)
            }
            if http.statusCode == 404 {
                return await checkFromRawPlist(session: session, current: current, currentBuild: currentBuild)
            }
            return .failure(.network("HTTP \(http.statusCode)"))
        } catch let error as UpdateError {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    private static func checkFromRawPlist(session: URLSession, current: String, currentBuild: String?) async -> Result<UpdateInfo?, UpdateError> {
        do {
            let (data, response) = try await session.data(from: rawInfoPlistURL)
            guard let http = response as? HTTPURLResponse else { return .failure(.invalidResponse) }
            guard http.statusCode == 200 else {
                if http.statusCode == 403 || http.statusCode == 429 { return .failure(.rateLimited) }
                return .failure(.network("HTTP \(http.statusCode)"))
            }
            let info = try parseInfoPlist(data)
            return .success(isNewer(remote: info, current: current, currentBuild: currentBuild) ? info : nil)
        } catch let error as UpdateError {
            return .failure(error)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    static func uniqueDestination(in directory: URL, filename: String) -> URL {
        let fm = FileManager.default
        let safeName = filename.replacingOccurrences(of: "/", with: "-")
        let initial = directory.appendingPathComponent(safeName)
        if !fm.fileExists(atPath: initial.path) { return initial }
        let stem = (safeName as NSString).deletingPathExtension
        let ext = (safeName as NSString).pathExtension
        for index in 1...999 {
            let candidateName = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return directory.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : ".\(ext)"))
    }

    static func download(
        _ info: UpdateInfo,
        mode: ProxyMode,
        port: Int?,
        onProgress: @Sendable @escaping (Double?) -> Void
    ) async -> Result<URL, UpdateError> {
        let session: URLSession
        do {
            session = try makeSession(mode: mode, port: port, timeout: 30)
        } catch let error as UpdateError {
            return .failure(error)
        } catch {
            return .failure(.downloadFailed(error.localizedDescription))
        }
        defer { session.invalidateAndCancel() }

        do {
            let (bytes, response) = try await session.bytes(from: info.downloadURL)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                return .failure(.downloadFailed("HTTP \(code)"))
            }
            let expected = response.expectedContentLength > 0 ? response.expectedContentLength : (info.assetSize ?? -1)
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ag-ledger-\(UUID().uuidString).tmp")
            FileManager.default.createFile(atPath: tmp.path, contents: nil)
            let handle = try FileHandle(forWritingTo: tmp)
            defer { try? handle.close() }

            var buffer = Data()
            buffer.reserveCapacity(65536)
            var received: Int64 = 0
            var lastReported = -1.0
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count >= 65536 {
                    try handle.write(contentsOf: buffer)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if expected > 0 {
                        let ratio = min(1.0, Double(received) / Double(expected))
                        if ratio - lastReported >= 0.01 {
                            lastReported = ratio
                            onProgress(ratio)
                        }
                    } else if lastReported < 0 {
                        lastReported = 0
                        onProgress(nil)
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
            }
            try handle.close()
            onProgress(1.0)

            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
            let dest = uniqueDestination(in: downloads, filename: info.assetName)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return .success(dest)
        } catch is CancellationError {
            return .failure(.downloadFailed("已取消下载"))
        } catch let error as UpdateError {
            return .failure(error)
        } catch {
            return .failure(.downloadFailed(error.localizedDescription))
        }
    }
}
