import Foundation

struct Tokens: Equatable, Sendable {
    var input = 0
    var read = 0
    var write = 0
    var output = 0
    var thinking = 0
    var total: Int { input + read + write + output }
    static func += (l: inout Self, r: Self) {
        l.input += r.input; l.read += r.read; l.write += r.write
        l.output += r.output; l.thinking += r.thinking
    }
}

struct Rate: Codable, Equatable, Sendable {
    var input, read, write, output: Double
    init(_ ordinary: Double, _ cached: Double, _ generated: Double, _ written: Double? = nil) {
        input = ordinary; read = cached; output = generated; write = written ?? ordinary
    }
    static let standard: [String: Rate] = [
        "Gemini 4 Hydrogen": Rate(1.5, 0.075, 7.5),
        "Gemini Helium": Rate(1.5, 0.075, 7.5),
        "Gemini 4 Neon": Rate(3, 0.15, 15),
        "Gemini 4 Carbon": Rate(4, 0.2, 20),
        "Gemini 4 Argon": Rate(4, 0.2, 20),
        "Gemini Titanium": Rate(6, 0.3, 30)
    ]
    static func key(_ name: String) -> String {
        let base = name.components(separatedBy: " (").first ?? name
        switch base {
        case "Gemini Hydrogen": return "Gemini 4 Hydrogen"
        case "Gemini 4 Helium": return "Gemini Helium"
        case "Gemini Neon": return "Gemini 4 Neon"
        case "Gemini 4 Titanium": return "Gemini Titanium"
        default: return base
        }
    }
    static func forCall(_ call: Call, overrides: [String:Rate]) -> Rate? {
        let key = key(call.model)
        if let rate = overrides[key] { return rate }
        guard var rate = standard[key] else { return nil }
        if ["Gemini 4 Carbon", "Gemini 4 Argon"].contains(key) {
            if call.time.timeIntervalSince1970 < 1_796_083_200 { rate = Rate(2, 0.1, 10) }
        } else if call.time.timeIntervalSince1970 >= 1_799_712_000 {
            rate.write = rate.input * 1.25
        }
        return rate
    }
}

struct Call: Identifiable, Sendable {
    let id: String
    let source: String
    let agent: String
    let time: Date
    let model: String
    let tokens: Tokens
}

struct Amount: Sendable {
    var tokens = Tokens()
    var input = 0.0, read = 0.0, write = 0.0, output = 0.0
    var count = 0, missing = 0
    var usd: Double { input + read + write + output }
    var hasPrice: Bool { count == 0 || missing < count }
    init() {}
    init(_ calls: [Call], rates: [String:Rate]) {
        for call in calls {
            count += 1
            let t = call.tokens
            tokens += t
            guard let rate = Rate.forCall(call, overrides: rates) else { missing += 1; continue }
            input += Double(t.input) * rate.input / 1e6
            read += Double(t.read) * rate.read / 1e6
            write += Double(t.write) * rate.write / 1e6
            output += Double(t.output) * rate.output / 1e6
        }
    }
}

struct Conversation: Identifiable, Sendable {
    let id: String
    let title: String
    let modified: Date?
    let turns: [Date]
    let calls: [Call]
    let notes: [String]
    var models: [String] { Set(calls.map(\.model)).sorted() }
    var children: Int { Set(calls.map(\.source)).subtracting([id]).count }
    var last: Date? { calls.last?.time ?? modified }
    func within(_ start: Date?, now: Date) -> Conversation {
        let selected = calls.filter { $0.time >= (start ?? .distantPast) && $0.time <= now }
        return Conversation(id: id, title: title, modified: modified, turns: turns, calls: selected, notes: notes)
    }
    func turn(_ time: Date) -> Int { turns.prefix(while: { $0 <= time }).count }
}

struct Snapshot: Sendable {
    var conversations: [Conversation] = []
    var warnings: [String] = []
    var error: String?
    var calls: [Call] { conversations.flatMap(\.calls) }
    var modelKeys: [String] { Set(calls.map { Rate.key($0.model) }).sorted() }
}

enum IntervalKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case week = "weekly", five = "5h"
    var id: String { rawValue }
    var label: String { self == .week ? "每周" : "5 小时" }
    var span: TimeInterval { self == .week ? 604800 : 18000 }
}
enum QuotaGroup: String, Codable, CaseIterable, Identifiable, Sendable {
    case gemini, third = "3p"
    var id: String { rawValue }
    var label: String { self == .gemini ? "Gemini" : "Claude / GPT" }
}

struct Limit: Codable, Equatable, Sendable {
    var end: Date
    var fraction: Double?
    var startKind: String = "官方同步"
    func start(_ kind: IntervalKind, now: Date) -> Date? {
        let date = end.addingTimeInterval(-kind.span)
        return date <= now && now < end ? date : nil
    }
}

enum ProxyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "system", manual = "manual"
    var id: String { rawValue }
    var label: String { self == .system ? "跟随系统代理" : "手动设置端口" }
}

struct Preferences: Codable, Sendable {
    var cny = true
    var exchange = 7.0
    var kind = IntervalKind.week
    var group = QuotaGroup.gemini
    var manual: Date?
    var rates: [String:Rate] = [:]
    var limits: [String:Limit] = [:]
    var automatic = true
    var lastSync: Date?
    var proxyMode = ProxyMode.system
    var proxyPort: Int?
    var autoCheckUpdates = true
    init() {}
    enum CodingKeys: String, CodingKey {
        case cny, exchange, kind, group, manual, rates, limits, automatic, lastSync, proxyMode, proxyPort, autoCheckUpdates
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cny = try c.decodeIfPresent(Bool.self, forKey: .cny) ?? true
        exchange = try c.decodeIfPresent(Double.self, forKey: .exchange) ?? 7.0
        kind = try c.decodeIfPresent(IntervalKind.self, forKey: .kind) ?? .week
        group = try c.decodeIfPresent(QuotaGroup.self, forKey: .group) ?? .gemini
        manual = try c.decodeIfPresent(Date.self, forKey: .manual)
        rates = try c.decodeIfPresent([String:Rate].self, forKey: .rates) ?? [:]
        limits = try c.decodeIfPresent([String:Limit].self, forKey: .limits) ?? [:]
        automatic = try c.decodeIfPresent(Bool.self, forKey: .automatic) ?? true
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
        proxyMode = try c.decodeIfPresent(ProxyMode.self, forKey: .proxyMode) ?? .system
        let rawPort = try c.decodeIfPresent(Int.self, forKey: .proxyPort)
        proxyPort = rawPort.flatMap { (1...65535).contains($0) ? $0 : nil }
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
    }
    var key: String { group.rawValue + "-" + kind.rawValue }
    var periodTitle: String { manual == nil ? group.label + " · " + kind.label : "自定义" }
    func start(at now: Date) -> Date? {
        if let manual { return manual <= now ? manual : nil }
        return limits[key]?.start(kind, now: now)
    }
    var factor: Double { cny ? exchange : 1 }
    var symbol: String { cny ? "¥" : "$" }
    func money(_ usd: Double, precise: Bool = false) -> String {
        let x = usd * factor
        let digits = precise ? 5 : (x > 0 && x < 0.01 ? 4 : 2)
        let threshold = precise ? 0.00001 : 0.0001
        if x > 0 && x < threshold { return "<" + symbol + (precise ? "0.00001" : "0.0001") }
        return symbol + x.formatted(.number.locale(Locale(identifier:"en_US")).precision(.fractionLength(digits)))
    }
    func money(_ total: Amount, precise: Bool = false) -> String {
        guard total.hasPrice else { return "待定价" }
        return money(total.usd, precise: precise) + (total.missing > 0 ? "*" : "")
    }
    static let defaultsKey = "ledger.settings.v1"
    static func load(_ defaults: UserDefaults = .standard) -> Self {
        if let data = defaults.data(forKey: defaultsKey), let prefs = try? JSONDecoder().decode(Self.self, from:data) { return prefs }
        return Self()
    }
    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey:Self.defaultsKey) }
    }
}

enum Scope: String, CaseIterable, Identifiable, Sendable {
    case all = "全部", today = "今天", cycle = "重置以来"
    var id: String { rawValue }
}

struct Row: Identifiable, Sendable {
    let chat: Conversation
    let amount: Amount
    var id: String { chat.id }
    var value: Double { chat.calls.isEmpty || !amount.hasPrice ? -1 : amount.usd }
}

struct Report: Sendable {
    let start: Date?
    let today: Amount
    let cycle: Amount?
    let all: Amount
    let rows: [Row]
    let active: Int
    let dayStart: Date
    init(_ snapshot: Snapshot, prefs: Preferences, now: Date, scope: Scope, calendar: Calendar = .autoupdatingCurrent) {
        let start = prefs.start(at: now)
        self.start = start
        let midnight = calendar.startOfDay(for: now)
        dayStart = midnight
        let chats = snapshot.conversations.map { $0.within(nil, now: now) }
        let calls = chats.flatMap(\.calls)
        active = chats.filter { !$0.calls.isEmpty }.count
        today = Amount(calls.filter { $0.time >= midnight }, rates:prefs.rates)
        all = Amount(calls, rates:prefs.rates)
        if let start {
            cycle = Amount(calls.filter { $0.time >= start }, rates:prefs.rates)
        } else {
            // If the entire possible window is empty, every possible reset yields zero.
            cycle = prefs.manual == nil && snapshot.error == nil && snapshot.warnings.isEmpty &&
                !calls.contains(where: { $0.time >= now.addingTimeInterval(-prefs.kind.span) }) &&
                !chats.contains(where: { !$0.notes.isEmpty && ($0.modified ?? .distantFuture) >= now.addingTimeInterval(-prefs.kind.span) }) ? Amount() : nil
        }
        rows = chats.compactMap { chat in
            if scope == .cycle && start == nil { return nil }
            let row = scope == .all ? chat : chat.within(scope == .today ? midnight : start, now: now)
            if row.calls.isEmpty && scope != .all { return nil }
            return Row(chat: row, amount: Amount(row.calls, rates:prefs.rates))
        }
    }
}

func number(_ n: Int) -> String { n.formatted(.number.locale(Locale(identifier:"en_US"))) }
func decimal(_ n: Double) -> String { n.formatted(.number.locale(Locale(identifier:"en_US")).grouping(.never).precision(.fractionLength(0...8))) }
func stamp(_ d: Date, _ format: String) -> String {
    let df = DateFormatter()
    df.locale = Locale(identifier:"zh_CN")
    df.calendar = Calendar(identifier: .gregorian)
    df.dateFormat = format
    return df.string(from:d)
}
