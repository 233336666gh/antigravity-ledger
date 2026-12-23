import Foundation
import Darwin

enum QuotaIssue: Error, Sendable {
    case unavailable, denied, signedOut, timeout, noDates, failure
    var message: String {
        switch self {
        case .denied: "官方查询被拒绝（403），请检查地区和账号资格。"
        case .signedOut: "请先登录 Antigravity CLI，再同步额度。"
        case .timeout: "官方查询超时，请检查网络后重试。"
        case .unavailable: "未找到官方 agy 工具。"
        case .noDates: "官方没有返回可用的下次重置时间。"
        case .failure: "暂时无法获取官方额度，请稍后重试。"
        }
    }
}

enum QuotaClient {
    static func parse(_ data: Data, now: Date) throws -> [String:Limit] {
        guard let object = try? JSONSerialization.jsonObject(with:data) else { throw QuotaIssue.noDates }
        let iso = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var result: [String:Limit] = [:]
        func walk(_ value: Any, depth: Int) {
            guard depth <= 12 else { return }
            if let rows = value as? [Any] {
                for row in rows { walk(row, depth:depth+1) }
                return
            }
            guard let dict = value as? [String:Any] else { return }
            if let id = dict["id"] as? String,
               let group = QuotaGroup.allCases.first(where:{ id.hasPrefix($0.rawValue + "-") }),
               let kind = IntervalKind.allCases.first(where:{ id == group.rawValue + "-" + $0.rawValue }),
               let date = (dict["reset_time"] ?? dict["resetTime"]) as? String,
               let end = fractional.date(from:date) ?? iso.date(from:date),
               end > now && end.timeIntervalSince(now) <= kind.span + 60 {
                let value = (dict["remaining_fraction"] ?? dict["remainingFraction"]) as? Double
                result[id] = Limit(end:end, fraction:value.flatMap { (0...1).contains($0) ? $0 : nil })
            }
            for child in dict.values { walk(child, depth:depth+1) }
        }
        walk(object,depth:0)
        guard !result.isEmpty else { throw QuotaIssue.noDates }
        return result
    }

    static func fetch() async -> Result<[String:Limit], QuotaIssue> {
        await Task.detached(priority:.utility) {
            let exe = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/agy")
            guard FileManager.default.isExecutableFile(atPath:exe.path) else { return .failure(.unavailable) }
            return await execute(exe, timeout: .seconds(25))
        }.value
    }

    static func execute(_ exe: URL, timeout: Duration) async -> Result<[String:Limit], QuotaIssue> {
        await Task.detached(priority:.utility) {
            let p = Process(), pipe = Pipe()
            p.executableURL = exe
            p.currentDirectoryURL = FileManager.default.temporaryDirectory
            p.arguments = ["usage","--json"]
            p.standardOutput = pipe; p.standardError = pipe; p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return .failure(.unavailable) }
            let watchdog = Task.detached {
                do { try await Task.sleep(for:timeout) } catch { return }
                guard p.isRunning else { return }
                p.terminate()
                // A stuck CLI can catch SIGTERM without exiting. Only stop our own child.
                do { try await Task.sleep(for:.seconds(2)) } catch { return }
                if p.isRunning, p.processIdentifier > 0 { _ = Darwin.kill(p.processIdentifier,SIGKILL) }
            }
            defer { watchdog.cancel() }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let str = String(decoding:output,as:UTF8.self)
            if p.terminationStatus != 0 {
                if str.contains("403") || str.contains("PERMISSION_DENIED") { return .failure(.denied) }
                if p.terminationReason == .uncaughtSignal || str.localizedCaseInsensitiveContains("timeout") { return .failure(.timeout) }
                if str.contains("401") || str.localizedCaseInsensitiveContains("login") || str.contains("UNAUTHENTICATED") { return .failure(.signedOut) }
                return .failure(.failure)
            }
            if let decoded = try? parse(output, now:Date()) { return .success(decoded) }
            if let first = str.firstIndex(of:"{"), let last = str.lastIndex(of:"}"), first < last,
               let parsed = try? parse(Data(str[first...last].utf8),now:Date()) { return .success(parsed) }
            return .failure(.noDates)
        }.value
    }
}
