import Foundation

struct AccountEvent: Codable, Equatable, Sendable {
    let ts: Int64
    let conversationId: String
    let stepFrom: Int
    let account: String
}

struct AccountEventIndex: Equatable, Sendable {
    static let empty = AccountEventIndex(events: [])

    private let byConversation: [String: [AccountEvent]]
    private let allSortedByTime: [AccountEvent]
    let accounts: [String]

    init(events: [AccountEvent]) {
        let valid = events.filter { !$0.conversationId.isEmpty && !$0.account.isEmpty }
        var grouped: [String: [AccountEvent]] = [:]
        var accountSet = Set<String>()
        for event in valid {
            grouped[event.conversationId, default: []].append(event)
            accountSet.insert(event.account)
        }
        for key in grouped.keys {
            grouped[key]?.sort { a, b in
                a.stepFrom == b.stepFrom ? a.ts < b.ts : a.stepFrom < b.stepFrom
            }
        }
        byConversation = grouped
        allSortedByTime = valid.sorted { $0.ts < $1.ts }
        accounts = accountSet.sorted()
    }

    static func load(from url: URL = AccountHook.eventsURL()) -> AccountEventIndex {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return .empty }
        let decoder = JSONDecoder()
        var events: [AccountEvent] = []
        for rawLine in data.split(separator: 0x0A) {
            let line = Data(rawLine)
            if line.isEmpty { continue }
            if let event = try? decoder.decode(AccountEvent.self, from: line) {
                events.append(event)
            }
        }
        return AccountEventIndex(events: events)
    }

    func account(for call: Call, conversationID: String) -> String? {
        let callTS = call.time.timeIntervalSince1970
        let stepIndex = call.id.split(separator: "/").last.flatMap { Int($0) }

        // 1. Direct match on the call's own conversation/source database.
        if let stepIndex, let directEvents = byConversation[call.source], !directEvents.isEmpty {
            let matched = directEvents.last { event in
                event.stepFrom <= stepIndex && callTS >= Double(event.ts) - 5
            }
            if let matched { return matched.account }
        }

        // 2. Conservative subagent fallback when subagent has no direct hook events.
        if call.source != conversationID,
           (byConversation[call.source]?.isEmpty ?? true),
           let parentEvents = byConversation[conversationID], !parentEvents.isEmpty {
            let upper = Int64(callTS.rounded(.up)) + 5
            let candidate = parentEvents.last { event in
                Double(event.ts) <= callTS + 5 && callTS - Double(event.ts) <= 600
            }
            if let candidate {
                let switched = allSortedByTime.contains { event in
                    event.ts >= candidate.ts && event.ts <= upper && event.account != candidate.account
                }
                if !switched { return candidate.account }
            }
        }

        // 3. Never guess.
        return nil
    }
}

enum AccountHookError: LocalizedError, Sendable {
    case invalidHooksJSON
    case io(String)

    var errorDescription: String? {
        switch self {
        case .invalidHooksJSON:
            return "现有 ~/.gemini/config/hooks.json 不是有效 JSON，已取消修改以避免覆盖原配置。"
        case .io(let detail):
            return "无法配置账号追踪钩子：\(detail)"
        }
    }
}

enum AccountHook {
    static let hookName = "antigravity-ledger-account-tracker"
    static let scriptRelativePath = "./scripts/antigravity-ledger-account-hook.sh"

    static func hooksJSONURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".gemini/config/hooks.json")
    }

    static func scriptURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".gemini/config/scripts/antigravity-ledger-account-hook.sh")
    }

    static func eventsURL(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".gemini/antigravity/ledger_account_events.jsonl")
    }

    static let scriptContent = """
    #!/bin/sh
    # Antigravity Ledger account attribution hook (PreInvocation)
    trap 'printf "{}\\n"' EXIT

    payload="$(cat 2>/dev/null || true)"
    [ -n "$payload" ] || exit 0

    storage="$HOME/Library/Application Support/Antigravity/app_storage.json"
    [ -r "$storage" ] || exit 0

    account="$(/usr/bin/plutil -extract 'agy\\.onboarding\\.lastLoginUsername' raw "$storage" 2>/dev/null | tr -d '\\r\\n')"
    [ -n "$account" ] || exit 0

    conv="$(printf '%s' "$payload" | /usr/bin/plutil -extract conversationId raw - 2>/dev/null | tr -d '\\r\\n')"
    [ -n "$conv" ] || exit 0

    step="$(printf '%s' "$payload" | /usr/bin/plutil -extract initialNumSteps raw - 2>/dev/null | tr -d '\\r\\n')"
    case "$step" in
      ''|*[!0-9]*) step=0 ;;
    esac

    ts="$(/bin/date +%s)"
    out_dir="$HOME/.gemini/antigravity"
    mkdir -p "$out_dir" 2>/dev/null || exit 0

    esc_conv="$(printf '%s' "$conv" | /usr/bin/sed 's/\\\\/\\\\\\\\/g; s/"/\\\\"/g')"
    esc_acc="$(printf '%s' "$account" | /usr/bin/sed 's/\\\\/\\\\\\\\/g; s/"/\\\\"/g')"

    printf '{"ts":%s,"conversationId":"%s","stepFrom":%s,"account":"%s"}\\n' "$ts" "$esc_conv" "$step" "$esc_acc" >> "$out_dir/ledger_account_events.jsonl" 2>/dev/null || true
    exit 0
    """ + "\n"

    static func isInstalled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let fm = FileManager.default
        let script = scriptURL(home: home)
        let hooks = hooksJSONURL(home: home)
        guard fm.isExecutableFile(atPath: script.path),
              let data = try? Data(contentsOf: hooks),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = root[hookName] as? [String: Any] else {
            return false
        }
        if let enabled = entry["enabled"] as? Bool, !enabled {
            return false
        }
        guard let handlers = entry["PreInvocation"] as? [[String: Any]] else {
            return false
        }
        return handlers.contains { ($0["command"] as? String) == scriptRelativePath }
    }

    static func install(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let fm = FileManager.default
        let script = scriptURL(home: home)
        let hooks = hooksJSONURL(home: home)

        do {
            try fm.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
            try scriptContent.write(to: script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        } catch {
            throw AccountHookError.io(error.localizedDescription)
        }

        var root: [String: Any] = [:]
        if fm.fileExists(atPath: hooks.path) {
            let data: Data
            do { data = try Data(contentsOf: hooks) }
            catch { throw AccountHookError.io(error.localizedDescription) }
            if !data.isEmpty {
                guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw AccountHookError.invalidHooksJSON
                }
                root = parsed
            }
        }

        root[hookName] = [
            "PreInvocation": [
                [
                    "type": "command",
                    "command": scriptRelativePath,
                    "timeout": 5
                ]
            ]
        ]

        do {
            let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try encoded.write(to: hooks, options: .atomic)
        } catch {
            throw AccountHookError.io(error.localizedDescription)
        }
    }

    static func uninstall(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let fm = FileManager.default
        let script = scriptURL(home: home)
        let hooks = hooksJSONURL(home: home)

        if fm.fileExists(atPath: script.path) {
            do { try fm.removeItem(at: script) }
            catch { throw AccountHookError.io(error.localizedDescription) }
        }

        guard fm.fileExists(atPath: hooks.path) else { return }
        let data: Data
        do { data = try Data(contentsOf: hooks) }
        catch { throw AccountHookError.io(error.localizedDescription) }
        guard !data.isEmpty,
              var root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        guard root.removeValue(forKey: hookName) != nil else { return }
        do {
            let encoded = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
            try encoded.write(to: hooks, options: .atomic)
        } catch {
            throw AccountHookError.io(error.localizedDescription)
        }
    }
}
