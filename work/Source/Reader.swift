import Foundation
import SQLite3

private enum ReadFailure: Error { case malformed, database, busy }

/// Extract only the known protobuf fields, skipping all variable-length payloads in place.
struct Fields {
    var integers: [Int:Int] = [:]
    var blobs: [Int:Data] = [:]
    init(_ data: Data, keeping keys: Set<Int>) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var i = 0
            func varint() throws -> UInt64 {
                var result: UInt64 = 0
                for shift in stride(from:0, through:63, by:7) {
                    guard i < bytes.count else { throw ReadFailure.malformed }
                    let v = bytes[i]; i += 1
                    guard shift < 63 || v < 2 else { throw ReadFailure.malformed }
                    result |= UInt64(v & 127) << shift
                    if v < 128 { return result }
                }
                throw ReadFailure.malformed
            }
            while i < bytes.count {
                let tag = try varint()
                let field = Int(tag >> 3)
                guard field > 0 else { throw ReadFailure.malformed }
                switch tag & 7 {
                case 0:
                    let v = try varint()
                    if keys.contains(field) { integers[field] = Int(exactly:v) }
                case 1: i += 8
                case 2:
                    guard let count = try Int(exactly:varint()), count <= bytes.count - i else { throw ReadFailure.malformed }
                    if keys.contains(field) { blobs[field] = Data(bytes[i..<(i+count)]) }
                    i += count
                case 5: i += 4
                default: throw ReadFailure.malformed
                }
                guard i <= bytes.count else { throw ReadFailure.malformed }
            }
        }
    }
    func timestamp() throws -> Date {
        guard let s = integers[1], (946684800...7258118400).contains(s) else { throw ReadFailure.malformed }
        return Date(timeIntervalSince1970: Double(s) + Double(integers[2] ?? 0)/1e9)
    }
}

private struct Signature: Equatable {
    let date: Date?
    let size: Int?
    let inode: UInt64?
    init(_ url: URL) {
        let attr = try? FileManager.default.attributesOfItem(atPath: url.path)
        date = attr?[.modificationDate] as? Date
        size = attr?[.size] as? Int
        inode = attr?[.systemFileNumber] as? UInt64
    }
    static func files(_ url: URL) -> [Signature] {
        ["","-wal","-journal"].map { Signature(URL(fileURLWithPath:url.path + $0)) }
    }
}

private final class Database {
    let handle: OpaquePointer
    let immutable: Bool
    init(_ url: URL, allowImmutable: Bool = true) throws {
        var db: OpaquePointer?
        let sidecars = ["-wal", "-shm", "-journal"].map { Signature(URL(fileURLWithPath: url.path + $0)) }
        // Only treat a DB as immutable when no WAL/SHM/journal sidecar files exist at all.
        // Live WAL DBs can have a 0-byte -wal alongside an active 32 KB -shm after checkpoint.
        let idle = allowImmutable && sidecars.allSatisfy { $0.inode == nil }
        let uri = url.absoluteString + (idle ? "?mode=ro&immutable=1" : "?mode=ro")
        let status = sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
        guard status == SQLITE_OK, let db else { sqlite3_close(db); throw ReadFailure.database }
        handle = db
        immutable = idle
        sqlite3_busy_timeout(db, 2000)
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; BEGIN", nil, nil, nil)
    }
    deinit { sqlite3_close(handle) }
    func rows(_ sql: String, _ row: (OpaquePointer) throws -> Bool) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle,sql,-1,&statement,nil) == SQLITE_OK, let statement else { throw ReadFailure.database }
        defer { sqlite3_finalize(statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: if try !row(statement) { return }
            case SQLITE_DONE: return
            default: throw ReadFailure.busy
            }
        }
    }
}

private func string(_ s: OpaquePointer, _ column: Int32) -> String {
    sqlite3_column_text(s,column).map { String(cString:$0) } ?? ""
}
private func blob(_ s: OpaquePointer, _ column: Int32) -> Data {
    guard let pointer = sqlite3_column_blob(s, column) else { return Data() }
    return Data(bytesNoCopy:UnsafeMutableRawPointer(mutating:pointer),count:Int(sqlite3_column_bytes(s,column)),deallocator:.none)
}

private struct Summary {
    var title = ""
    var parent = ""
    var agent = ""
    var modified: Date?
}
private struct Step {
    let index: Int
    let time: Date
    let modelID: Int
    let tokens: Tokens
}
private struct Part {
    var steps: [Step] = []
    var turns: [Date] = []
    var names: [Int:String] = [:]
    var notes: [String] = []
}

actor LocalReader {
    private var cache: [URL:([Signature],Part)] = [:]
    private let root: URL
    init(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity")) { self.root = root }

    private func summaries(_ url: URL) throws -> [String:Summary] {
        let db = try Database(url)
        var entries: [String:Summary] = [:]
        let formatter = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        try db.rows("SELECT conversation_id, title, substr(preview,1,120), parent_conversation_id, agent_name, last_modified_time FROM conversation_summaries") { row in
            let title = string(row,1).trimmingCharacters(in:.whitespacesAndNewlines)
            let dt = string(row,5).replacingOccurrences(of:" ", with:"T")
            let display = (title.isEmpty ? string(row,2) : title).split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
            entries[string(row,0)] = Summary(title:display, parent:string(row,3), agent:string(row,4),
                modified:fractional.date(from:dt) ?? formatter.date(from:dt))
            return true
        }
        return entries
    }

    private func readPart(_ url: URL, allowImmutable: Bool = true) throws -> (Part, Bool) {
        let db = try Database(url, allowImmutable: allowImmutable)
        var result = Part()
        var malformed = 0
        try db.rows("SELECT idx, step_type, metadata FROM steps ORDER BY idx") { row in
            do {
                let metadata = try Fields(blob(row,2), keeping:[1,3,9,11])
                let isTurn = sqlite3_column_int(row,1) == 14 && metadata.integers[3] == 4
                if !isTurn && metadata.blobs[9] == nil { return true }
                guard let timestamp = metadata.blobs[1] else { throw ReadFailure.malformed }
                let time = try Fields(timestamp,keeping:[1,2]).timestamp()
                if isTurn { result.turns.append(time) }
                if let bytes = metadata.blobs[9] {
                    let u = try Fields(bytes, keeping:[1,2,3,4,5,9,10]).integers
                    guard u.values.allSatisfy({ $0 < 10_000_000_000 }) else { throw ReadFailure.malformed }
                    let tokens = Tokens(input:u[2] ?? 0,read:u[5] ?? 0,write:u[4] ?? 0,
                                        output:u[3] ?? ((u[9] ?? 0)+(u[10] ?? 0)),thinking:u[9] ?? 0)
                    if tokens.total > 0 {
                        result.steps.append(Step(index:Int(sqlite3_column_int64(row,0)),time:time,
                                               modelID:u[1] ?? metadata.integers[11] ?? 0,tokens:tokens))
                    }
                }
            } catch { malformed += 1 }
            return true
        }
        if malformed > 0 { result.notes.append("\(malformed) 条记录解析失败") }
        let needed = Set(result.steps.map(\.modelID))
        if !needed.isEmpty {
            // Fetch the model label from generation metadata, not prompt text or step payload.
            try? db.rows("SELECT data FROM gen_metadata ORDER BY idx") { row in
                guard let gen = try? Fields(blob(row,0),keeping:[1]).blobs[1],
                      let info = try? Fields(gen, keeping:[3,4,21]), let label = info.blobs[21], label.count < 250,
                      let name = String(data:label,encoding:.utf8), !name.isEmpty else { return true }
                let model = info.blobs[4].flatMap { try? Fields($0,keeping:[1]).integers[1] } ?? info.integers[3]
                if let model { result.names[model] = name }
                return !needed.isSubset(of:result.names.keys)
            }
        }
        return (result, db.immutable)
    }

    private func part(_ url: URL, force: Bool) throws -> Part {
        var allowImmutable = true
        var lastError: Error = ReadFailure.busy
        for attempt in 0..<2 {
            let signature = Signature.files(url)
            if !force, attempt == 0, let (old, cached) = cache[url], old == signature { return cached }
            do {
                let (result, usedImmutable) = try readPart(url, allowImmutable: allowImmutable)
                let unchanged = Signature.files(url) == signature
                if !usedImmutable || unchanged {
                    cache[url] = (signature, result)
                    return result
                }
                allowImmutable = false
            } catch {
                lastError = error
                if allowImmutable {
                    allowImmutable = false
                    continue
                }
                throw error
            }
        }
        throw lastError
    }

    func load(force: Bool = false) -> Snapshot {
        let folder = root.appendingPathComponent("conversations")
        guard let files = try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) else {
            return Snapshot(error:"无法读取 ~/.gemini/antigravity/conversations，请检查 Antigravity 数据目录和访问权限。")
        }
        var data = Snapshot()
        let summaryFile = root.appendingPathComponent("conversation_summaries.db")
        var info: [String:Summary] = [:]
        do { info = try summaries(summaryFile) }
        catch { data.warnings.append("无法读取索引，子任务暂时单独显示。") }
        let dbFiles = files.filter { $0.pathExtension == "db" }
        cache = cache.filter { dbFiles.contains($0.key) }
        var parts: [String:Part] = [:]
        for file in dbFiles {
            let id = file.deletingPathExtension().lastPathComponent
            do { parts[id] = try part(file,force:force) }
            catch {
                var saved = cache[file]?.1 ?? Part()
                saved.notes.append(saved.steps.isEmpty ? "数据库暂时不可读" : "暂时显示上次结果")
                data.warnings.append("\(id.prefix(6)) 读取失败，稍后自动重试。")
                parts[id] = saved
            }
        }
        for file in files where file.pathExtension == "pb" {
            let id = file.deletingPathExtension().lastPathComponent
            if parts[id] == nil { parts[id] = Part(notes:["旧版 .pb 无用量明细"]) }
        }
        func parent(_ id: String) -> String {
            var seen: Set<String> = []
            var next = id
            while let up = info[next]?.parent, !up.isEmpty {
                if !seen.insert(next).inserted { return seen.min() ?? id }
                next = up
            }
            return next
        }
        let grouped = Dictionary(grouping:parts.keys,by:parent)
        for (id,members) in grouped {
            let main = info[id] ?? Summary()
            let title = main.title.isEmpty ? "对话 " + String(id.prefix(8)) : main.title
            var calls: [Call] = []
            var notes: [String] = []
            for key in members {
                guard let part = parts[key] else { continue }
                let name = info[key]?.agent ?? ""
                let agent = key == id ? "主对话" : (name.isEmpty ? "子任务" : name) + " · " + String(key.prefix(5))
                notes += part.notes
                for step in part.steps {
                    let model = part.names[step.modelID] ?? "模型 #\(step.modelID)"
                    calls.append(Call(id:"\(key)/\(step.index)",source:key,agent:agent,time:step.time,model:model,tokens:step.tokens))
                }
            }
            if parts[id] == nil { notes.append("缺少主对话记录") }
            if calls.isEmpty && notes.isEmpty { notes.append("暂无用量明细") }
            calls.sort { $0.time == $1.time ? $0.id < $1.id : $0.time < $1.time }
            data.conversations.append(Conversation(id:id,title:title,modified:main.modified,turns:parts[id]?.turns.sorted() ?? [],
                                                   calls:calls,notes:notes))
        }
        data.conversations.sort { ($0.last ?? .distantPast) > ($1.last ?? .distantPast) }
        return data
    }
}

enum AccountReader {
    static var defaultAppStorage: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Antigravity/app_storage.json")
    }
    static var defaultStateDB: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Antigravity/User/globalStorage/state.vscdb")
    }
    /// Reads only `agy.onboarding.lastLoginUsername` from live Antigravity `app_storage.json`.
    static func parseAppStorage(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let username = (obj["agy.onboarding.lastLoginUsername"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !username.isEmpty else {
            return nil
        }
        return username
    }
    /// Reads only `email` (fallback `name`) from legacy `antigravityAuthStatus`. Never reads or retains credentials.
    static func parseAuthStatus(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let email = (obj["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty {
            return email
        }
        if let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return nil
    }
    static func currentAccount(appStorage: URL = defaultAppStorage, stateDB: URL = defaultStateDB) -> String? {
        if let data = try? Data(contentsOf: appStorage),
           let live = parseAppStorage(data) {
            return live
        }
        guard FileManager.default.fileExists(atPath: stateDB.path),
              let db = try? Database(stateDB) else { return nil }
        var result: String?
        try? db.rows("SELECT value FROM ItemTable WHERE key='antigravityAuthStatus' LIMIT 1") { row in
            let text = string(row, 0)
            result = parseAuthStatus(Data(text.utf8))
            return false
        }
        return result
    }
}
