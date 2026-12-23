import Foundation
import CFNetwork

enum UpdateError: Error, Equatable, Sendable {
    case invalidPort
    case invalidResponse
    case rateLimited
    case network(String)
    case downloadFailed(String)
    case invalidPackage(String)
    case notWritable(String)
    case installFailed(String)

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
        case .invalidPackage(let detail):
            return "更新包校验失败：\(detail)"
        case .notWritable(let detail):
            return "无法直接覆盖当前位置的应用（\(detail)），请先将应用移至「应用程序」文件夹后再更新。"
        case .installFailed(let detail):
            return "安装更新失败：\(detail)"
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
    case preparing(UpdateInfo)
    case readyToRestart(UpdateInfo, stagedAppURL: URL, stagingDir: URL)
    case restarting(UpdateInfo)
    case downloaded(UpdateInfo, fileURL: URL)
    case failed(UpdateError)
}

enum Updater {
    static let repo = "233336666gh/antigravity-ledger"
    static let repoURL = URL(string: "https://github.com/\(repo)")!
    static let releasesURL = URL(string: "https://github.com/\(repo)/releases")!
    static let latestReleaseWebURL = URL(string: "https://github.com/\(repo)/releases/latest")!
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
    static let rawInfoPlistURL = URL(string: "https://raw.githubusercontent.com/\(repo)/main/work/Info.plist")!
    static let sourceZipURL = URL(string: "https://github.com/\(repo)/archive/refs/heads/main.zip")!
    static let slimAssetName = "Antigravity-Ledger-Update-Mac.zip"
    static let fullAssetName = "Antigravity-Ledger-Mac.zip"

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4"
    }

    static var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "11"
    }

    static var hasBundledAgy: Bool {
        let agy = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/agy")
        return FileManager.default.isExecutableFile(atPath: agy.path)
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

    static func parseTagFromRedirectURL(_ url: URL) -> String? {
        let marker = "/releases/tag/"
        guard let range = url.path.range(of: marker) else { return nil }
        let rawTag = String(url.path[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !rawTag.isEmpty else { return nil }
        return rawTag
    }

    static func parseRelease(_ data: Data, preferSlim: Bool = hasBundledAgy) throws -> UpdateInfo {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let html = obj["html_url"] as? String,
              let pageURL = URL(string: html) else {
            throw UpdateError.invalidResponse
        }
        let body = (obj["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let version = tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
        let assets = obj["assets"] as? [[String: Any]] ?? []
        let zipAssets = assets.filter {
            guard let name = $0["name"] as? String else { return false }
            return name.lowercased().hasSuffix(".zip")
        }
        let preferred: [String: Any]?
        if preferSlim {
            preferred = zipAssets.first { ($0["name"] as? String ?? "").localizedCaseInsensitiveContains("update") }
                ?? zipAssets.first
        } else {
            preferred = zipAssets.first { !($0["name"] as? String ?? "").localizedCaseInsensitiveContains("update") }
                ?? zipAssets.first
        }
        let chosen = preferred ?? assets.first {
            guard let name = $0["name"] as? String else { return false }
            return name.lowercased().hasSuffix(".dmg")
        }
        if let asset = chosen,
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
                if let webInfo = await checkFromWebRedirect(session: session, current: current, currentBuild: currentBuild) {
                    return webInfo
                }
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

    private static func checkFromWebRedirect(session: URLSession, current: String, currentBuild: String?) async -> Result<UpdateInfo?, UpdateError>? {
        do {
            let (_, response) = try await session.data(from: latestReleaseWebURL)
            guard let finalURL = response.url, let rawTag = parseTagFromRedirectURL(finalURL) else {
                return nil
            }
            let version = rawTag.hasPrefix("v") || rawTag.hasPrefix("V") ? String(rawTag.dropFirst()) : rawTag
            let candidates = hasBundledAgy ? [slimAssetName, fullAssetName] : [fullAssetName, slimAssetName]
            for assetName in candidates {
                let assetURL = URL(string: "https://github.com/\(repo)/releases/download/\(rawTag)/\(assetName)")!
                var head = URLRequest(url: assetURL)
                head.httpMethod = "HEAD"
                if let (_, headResp) = try? await session.data(for: head),
                   let headHTTP = headResp as? HTTPURLResponse,
                   (200...299).contains(headHTTP.statusCode) {
                    let size = headHTTP.expectedContentLength > 0 ? headHTTP.expectedContentLength : nil
                    let info = UpdateInfo(
                        version: version,
                        build: nil,
                        notes: "",
                        pageURL: finalURL,
                        downloadURL: assetURL,
                        assetName: assetName,
                        assetSize: size,
                        isReleaseAsset: true
                    )
                    return .success(isNewer(remote: info, current: current, currentBuild: currentBuild) ? info : nil)
                }
            }
            return nil
        } catch {
            return nil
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
        toDestination: URL? = nil,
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

            let dest: URL
            if let toDestination {
                try? FileManager.default.removeItem(at: toDestination)
                dest = toDestination
            } else {
                let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
                dest = uniqueDestination(in: downloads, filename: info.assetName)
            }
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

    @discardableResult
    private static func runTool(_ executable: String, _ arguments: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }

    private static func findAppBundle(in root: URL, maxDepth: Int = 3) -> URL? {
        let fm = FileManager.default
        func search(_ dir: URL, depth: Int) -> URL? {
            guard depth <= maxDepth,
                  let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
                return nil
            }
            for item in entries {
                if item.pathExtension == "app" {
                    let exe = item.appendingPathComponent("Contents/MacOS/Ledger")
                    let plist = item.appendingPathComponent("Contents/Info.plist")
                    if fm.fileExists(atPath: exe.path) && fm.fileExists(atPath: plist.path) {
                        return item
                    }
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    if let found = search(item, depth: depth + 1) { return found }
                }
            }
            return nil
        }
        return search(root, depth: 0)
    }

    static func stageUpdateArchive(
        _ zipURL: URL,
        currentAppURL: URL = Bundle.main.bundleURL,
        expectedBundleID: String = Bundle.main.bundleIdentifier ?? "local.codex.antigravity-ledger",
        requireWritableTarget: Bool = true
    ) async -> Result<(stagedApp: URL, stagingDir: URL), UpdateError> {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if requireWritableTarget {
                let parent = currentAppURL.deletingLastPathComponent()
                guard currentAppURL.pathExtension == "app", fm.isWritableFile(atPath: parent.path) else {
                    return .failure(.notWritable(parent.path))
                }
            }
            let stagingDir = fm.temporaryDirectory.appendingPathComponent("ag-ledger-stage-\(UUID().uuidString)", isDirectory: true)
            let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
            do {
                try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
            } catch {
                return .failure(.invalidPackage(error.localizedDescription))
            }

            func fail(_ error: UpdateError) -> Result<(stagedApp: URL, stagingDir: URL), UpdateError> {
                try? fm.removeItem(at: stagingDir)
                return .failure(error)
            }

            guard runTool("/usr/bin/ditto", ["-x", "-k", zipURL.path, extractDir.path]) == 0 else {
                return fail(.invalidPackage("解压更新包失败"))
            }
            guard let foundApp = findAppBundle(in: extractDir) else {
                return fail(.invalidPackage("压缩包中未找到可用的应用包（可能为源码包）"))
            }

            let stagedPlistURL = foundApp.appendingPathComponent("Contents/Info.plist")
            guard let stagedPlistData = try? Data(contentsOf: stagedPlistURL),
                  let stagedPlist = try? PropertyListSerialization.propertyList(from: stagedPlistData, options: [], format: nil) as? [String: Any],
                  (stagedPlist["CFBundleIdentifier"] as? String) == expectedBundleID else {
                return fail(.invalidPackage("应用标识符不匹配"))
            }

            var modified = false

            // Carry over bundled `agy` CLI helper when updating with a slim update zip.
            let currentAgy = currentAppURL.appendingPathComponent("Contents/Helpers/agy")
            let stagedAgy = foundApp.appendingPathComponent("Contents/Helpers/agy")
            if !fm.fileExists(atPath: stagedAgy.path), fm.isExecutableFile(atPath: currentAgy.path) {
                do {
                    try fm.createDirectory(at: stagedAgy.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.copyItem(at: currentAgy, to: stagedAgy)
                    modified = true
                } catch {
                    return fail(.invalidPackage("复制内置 agy 组件失败：\(error.localizedDescription)"))
                }
            }

            // Preserve private default share invite URL across public slim updates.
            if stagedPlist["LedgerDefaultShareURL"] == nil {
                let currentPlistURL = currentAppURL.appendingPathComponent("Contents/Info.plist")
                if let currentPlistData = try? Data(contentsOf: currentPlistURL),
                   let currentPlist = try? PropertyListSerialization.propertyList(from: currentPlistData, options: [], format: nil) as? [String: Any],
                   let shareURL = currentPlist["LedgerDefaultShareURL"] as? String, !shareURL.isEmpty {
                    var updated = stagedPlist
                    updated["LedgerDefaultShareURL"] = shareURL
                    if let outData = try? PropertyListSerialization.data(fromPropertyList: updated, format: .xml, options: 0) {
                        try? outData.write(to: stagedPlistURL, options: .atomic)
                        modified = true
                    }
                }
            }

            _ = runTool("/usr/bin/xattr", ["-dr", "com.apple.FinderInfo", foundApp.path])
            _ = runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", foundApp.path])

            if modified {
                guard runTool("/usr/bin/codesign", ["--force", "--sign", "-", foundApp.path]) == 0 else {
                    return fail(.invalidPackage("重新签名更新包失败"))
                }
            }
            guard runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", foundApp.path]) == 0 else {
                return fail(.invalidPackage("应用签名校验失败"))
            }

            let finalStagedApp = stagingDir.appendingPathComponent("Antigravity 账本.app")
            do {
                try fm.moveItem(at: foundApp, to: finalStagedApp)
                try? fm.removeItem(at: extractDir)
            } catch {
                return fail(.invalidPackage("暂存更新包失败：\(error.localizedDescription)"))
            }
            return .success((stagedApp: finalStagedApp, stagingDir: stagingDir))
        }.value
    }

    static let relaunchScript = """
    #!/bin/sh
    OLD_PID="$1"
    TARGET_APP="$2"
    STAGED_APP="$3"
    STAGING_DIR="$4"
    BACKUP_APP="${TARGET_APP}.backup-$$"

    i=0
    while [ "$i" -lt 30 ]; do
      if ! /bin/kill -0 "$OLD_PID" 2>/dev/null; then
        break
      fi
      /bin/sleep 0.1
      i=$((i + 1))
    done

    if /bin/kill -0 "$OLD_PID" 2>/dev/null; then
      /bin/kill -TERM "$OLD_PID" 2>/dev/null || true
      j=0
      while [ "$j" -lt 20 ]; do
        if ! /bin/kill -0 "$OLD_PID" 2>/dev/null; then
          break
        fi
        /bin/sleep 0.1
        j=$((j + 1))
      done
    fi

    if /bin/kill -0 "$OLD_PID" 2>/dev/null; then
      /bin/kill -KILL "$OLD_PID" 2>/dev/null || true
      /bin/sleep 0.1
    fi

    if [ ! -d "$STAGED_APP" ]; then
      exit 1
    fi

    if [ -e "$TARGET_APP" ]; then
      /bin/mv "$TARGET_APP" "$BACKUP_APP" || exit 1
    fi

    if ! /bin/mv "$STAGED_APP" "$TARGET_APP"; then
      if [ -e "$BACKUP_APP" ]; then
        /bin/mv "$BACKUP_APP" "$TARGET_APP" 2>/dev/null || true
      fi
      exit 1
    fi

    if [ -e "$BACKUP_APP" ]; then
      /bin/rm -rf "$BACKUP_APP" 2>/dev/null || true
    fi
    /bin/rm -rf "$STAGING_DIR" 2>/dev/null || true

    if [ "${SKIP_RELAUNCH:-0}" != "1" ]; then
      /bin/sleep 0.3
      /usr/bin/open "$TARGET_APP" 2>/dev/null || true
    fi
    exit 0
    """ + "\n"

    static func applyAndRelaunch(
        stagedApp: URL,
        stagingDir: URL,
        targetApp: URL = Bundle.main.bundleURL,
        currentPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        skipRelaunch: Bool = false
    ) throws {
        let fm = FileManager.default
        let scriptURL = stagingDir.appendingPathComponent("apply-update.sh")
        try relaunchScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [scriptURL.path, String(currentPID), targetApp.path, stagedApp.path, stagingDir.path]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        if skipRelaunch {
            var env = ProcessInfo.processInfo.environment
            env["SKIP_RELAUNCH"] = "1"
            proc.environment = env
        }
        try proc.run()
    }
}
