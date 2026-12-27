import Foundation

struct Tokens: Equatable, Sendable {
    var input = 0
    var read = 0
    var write = 0
    var output = 0
    var thinking = 0
    var total: Int { input + read + write + output }
    var promptTokens: Int { input + read + write }
    var cacheHitRate: Double? { promptTokens > 0 ? Double(read) / Double(promptTokens) : nil }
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
        case "Gemini Carbon": return "Gemini 4 Carbon"
        case "Gemini Argon": return "Gemini 4 Argon"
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

struct Amount: Sendable, Equatable {
    var tokens = Tokens()
    var input = 0.0, read = 0.0, write = 0.0, output = 0.0
    var saved = 0.0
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
            saved += Double(t.read) * max(0, rate.input - rate.read) / 1e6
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

struct QuotaUsage: Equatable, Sendable {
    let remainingFraction: Double
    let usedFraction: Double
    let myUSD: Double?
    let partnerUSD: Double?
    let myShareRatio: Double?
    let myEstimatedFraction: Double?

    init?(limit: Limit?, interval: IntervalKind, now: Date, manualStart: Date?, myAmount: Amount?, partnerUSD: Double?) {
        guard manualStart == nil,
              let limit,
              limit.start(interval, now: now) != nil,
              let rawRemaining = limit.fraction,
              rawRemaining.isFinite else { return nil }
        let remaining = min(1.0, max(0.0, rawRemaining))
        let used = min(1.0, max(0.0, 1.0 - remaining))
        remainingFraction = remaining
        usedFraction = used

        if let myAmount, myAmount.hasPrice, myAmount.usd.isFinite,
           let rawPartner = partnerUSD, rawPartner.isFinite, rawPartner >= 0 {
            let mine = max(0.0, myAmount.usd)
            let other = max(0.0, rawPartner)
            let combined = mine + other
            myUSD = mine
            self.partnerUSD = other
            if combined > 0 {
                let ratio = mine / combined
                myShareRatio = ratio
                myEstimatedFraction = used * ratio
            } else if used == 0 {
                myShareRatio = 0
                myEstimatedFraction = 0
            } else {
                myShareRatio = nil
                myEstimatedFraction = nil
            }
        } else {
            myUSD = nil
            self.partnerUSD = nil
            myShareRatio = nil
            myEstimatedFraction = nil
        }
    }

    static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "0%" }
        let clamped = min(1.0, max(0.0, value))
        let normalized = clamped < 0.0005 ? 0.0 : clamped
        return normalized.formatted(.percent.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...1)))
    }

    var summary: String {
        if let mine = myEstimatedFraction {
            return "已用 " + Self.percent(usedFraction) + "（自己约 " + Self.percent(mine) + "）"
        }
        return "已用 " + Self.percent(usedFraction)
    }

    func detail(prefs: Preferences) -> String {
        var text = "已用 \(Self.percent(usedFraction))（剩余 \(Self.percent(remainingFraction))）"
        if let mine = myEstimatedFraction,
           let myUSD,
           let partnerUSD,
           let ratio = myShareRatio {
            text += " · 按金额估算：我 \(prefs.money(myUSD)) / 合计 \(prefs.money(myUSD + partnerUSD))（占比 \(Self.percent(ratio))）→ 自己约用 \(Self.percent(mine))"
        }
        return text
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
    var manualWeekly: Date?
    var manualFiveHour: Date?
    var manual: Date? {
        get { manualStart(for: kind) }
        set { setManualStart(newValue, for: kind) }
    }
    var rates: [String:Rate] = [:]
    var limits: [String:Limit] = [:]
    var automatic = true
    var lastSync: Date?
    var proxyMode = ProxyMode.system
    var proxyPort: Int?
    var autoCheckUpdates = true
    var knownAccounts: [String] = []
    var callAccounts: [String:String] = [:]
    var manualAccounts: [String:String] = [:]
    init() {}
    enum CodingKeys: String, CodingKey {
        case cny, exchange, kind, group, manual, manualWeekly, manualFiveHour, rates, limits, automatic, lastSync, proxyMode, proxyPort, autoCheckUpdates, knownAccounts, callAccounts, manualAccounts
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cny = try c.decodeIfPresent(Bool.self, forKey: .cny) ?? true
        exchange = try c.decodeIfPresent(Double.self, forKey: .exchange) ?? 7.0
        kind = try c.decodeIfPresent(IntervalKind.self, forKey: .kind) ?? .week
        group = try c.decodeIfPresent(QuotaGroup.self, forKey: .group) ?? .gemini
        manualWeekly = try c.decodeIfPresent(Date.self, forKey: .manualWeekly)
        manualFiveHour = try c.decodeIfPresent(Date.self, forKey: .manualFiveHour)
        if let legacyManual = try c.decodeIfPresent(Date.self, forKey: .manual) {
            if kind == .week && manualWeekly == nil { manualWeekly = legacyManual }
            if kind == .five && manualFiveHour == nil { manualFiveHour = legacyManual }
        }
        rates = try c.decodeIfPresent([String:Rate].self, forKey: .rates) ?? [:]
        limits = try c.decodeIfPresent([String:Limit].self, forKey: .limits) ?? [:]
        automatic = try c.decodeIfPresent(Bool.self, forKey: .automatic) ?? true
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
        proxyMode = try c.decodeIfPresent(ProxyMode.self, forKey: .proxyMode) ?? .system
        let rawPort = try c.decodeIfPresent(Int.self, forKey: .proxyPort)
        proxyPort = rawPort.flatMap { (1...65535).contains($0) ? $0 : nil }
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? true
        knownAccounts = try c.decodeIfPresent([String].self, forKey: .knownAccounts) ?? []
        callAccounts = try c.decodeIfPresent([String:String].self, forKey: .callAccounts) ?? [:]
        manualAccounts = try c.decodeIfPresent([String:String].self, forKey: .manualAccounts) ?? [:]
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(cny, forKey: .cny)
        try c.encode(exchange, forKey: .exchange)
        try c.encode(kind, forKey: .kind)
        try c.encode(group, forKey: .group)
        try c.encodeIfPresent(manualWeekly, forKey: .manualWeekly)
        try c.encodeIfPresent(manualFiveHour, forKey: .manualFiveHour)
        try c.encode(rates, forKey: .rates)
        try c.encode(limits, forKey: .limits)
        try c.encode(automatic, forKey: .automatic)
        try c.encodeIfPresent(lastSync, forKey: .lastSync)
        try c.encode(proxyMode, forKey: .proxyMode)
        try c.encodeIfPresent(proxyPort, forKey: .proxyPort)
        try c.encode(autoCheckUpdates, forKey: .autoCheckUpdates)
        try c.encode(knownAccounts, forKey: .knownAccounts)
        try c.encode(callAccounts, forKey: .callAccounts)
        try c.encode(manualAccounts, forKey: .manualAccounts)
    }
    var key: String { key(for: kind) }
    func key(for interval: IntervalKind) -> String { group.rawValue + "-" + interval.rawValue }
    func manualStart(for interval: IntervalKind) -> Date? { interval == .week ? manualWeekly : manualFiveHour }
    mutating func setManualStart(_ date: Date?, for interval: IntervalKind) {
        if interval == .week { manualWeekly = date } else { manualFiveHour = date }
    }
    func periodTitle(for interval: IntervalKind) -> String {
        manualStart(for: interval) == nil ? group.label + " · " + interval.label : "自定义"
    }
    var periodTitle: String { periodTitle(for: kind) }
    func start(for interval: IntervalKind, at now: Date) -> Date? {
        if let m = manualStart(for: interval) { return m <= now ? m : nil }
        return limits[key(for: interval)]?.start(interval, now: now)
    }
    func start(at now: Date) -> Date? { start(for: kind, at: now) }
    func account(for call: Call, conversationID: String, events: AccountEventIndex = .empty) -> String? {
        if let explicit = manualAccounts[conversationID], !explicit.isEmpty { return explicit }
        if let hooked = events.account(for: call, conversationID: conversationID), !hooked.isEmpty { return hooked }
        if let auto = callAccounts[call.id], !auto.isEmpty { return auto }
        return nil
    }
    func accountSummary(for chat: Conversation, events: AccountEventIndex = .empty) -> String? {
        if let explicit = manualAccounts[chat.id], !explicit.isEmpty { return explicit }
        let names = Set(chat.calls.compactMap { account(for: $0, conversationID: chat.id, events: events) })
        if names.count == 1 { return names.first }
        if names.count > 1 { return "多账号" }
        return nil
    }
    func accounts(in snapshot: Snapshot, events: AccountEventIndex = .empty) -> [String] {
        var set = Set(knownAccounts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        for v in manualAccounts.values where !v.isEmpty { set.insert(v) }
        for v in callAccounts.values where !v.isEmpty { set.insert(v) }
        for v in events.accounts where !v.isEmpty { set.insert(v) }
        return set.sorted()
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
    case weekly = "周限额", fiveHour = "5 小时", today = "今天", all = "全部"
    var id: String { rawValue }
}

enum AccountFilter: Hashable, Sendable {
    case all
    case account(String)
    case unassigned
    var label: String {
        switch self {
        case .all: return "全部账号"
        case .account(let name): return name
        case .unassigned: return "未归类"
        }
    }
}

struct Row: Identifiable, Sendable {
    let chat: Conversation
    let amount: Amount
    var id: String { chat.id }
    var value: Double { chat.calls.isEmpty || !amount.hasPrice ? -1 : amount.usd }
}

struct Report: Sendable {
    let weeklyStart: Date?
    let fiveHourStart: Date?
    let weekly: Amount?
    let fiveHour: Amount?
    let start: Date?
    let cycle: Amount?
    let today: Amount
    let all: Amount
    let selected: Amount
    let rows: [Row]
    let active: Int
    let dayStart: Date
    init(_ snapshot: Snapshot, prefs: Preferences, now: Date, scope: Scope, accountFilter: AccountFilter = .all, modelFilter: String? = nil, events: AccountEventIndex = .empty, calendar: Calendar = .autoupdatingCurrent) {
        let wStart = prefs.start(for: .week, at: now)
        let fStart = prefs.start(for: .five, at: now)
        weeklyStart = wStart
        fiveHourStart = fStart
        start = prefs.kind == .week ? wStart : fStart
        let midnight = calendar.startOfDay(for: now)
        dayStart = midnight
        let chats: [Conversation] = snapshot.conversations.compactMap { original in
            let base = original.within(nil, now: now)
            let filteredCalls: [Call]
            switch accountFilter {
            case .all:
                filteredCalls = base.calls
            case .account(let name):
                filteredCalls = base.calls.filter { prefs.account(for: $0, conversationID: base.id, events: events) == name }
            case .unassigned:
                filteredCalls = base.calls.filter { prefs.account(for: $0, conversationID: base.id, events: events) == nil }
            }
            let matchedCalls = modelFilter.map { target in
                filteredCalls.filter { Rate.key($0.model) == target }
            } ?? filteredCalls
            if (accountFilter != .all || modelFilter != nil) && matchedCalls.isEmpty { return nil }
            return Conversation(id: base.id, title: base.title, modified: base.modified, turns: base.turns, calls: matchedCalls, notes: base.notes)
        }
        let calls = chats.flatMap(\.calls)
        active = chats.filter { !$0.calls.isEmpty }.count
        today = Amount(calls.filter { $0.time >= midnight }, rates:prefs.rates)
        all = Amount(calls, rates:prefs.rates)
        func windowAmount(_ windowStart: Date?, interval: IntervalKind) -> Amount? {
            if let windowStart {
                return Amount(calls.filter { $0.time >= windowStart }, rates: prefs.rates)
            }
            let empty = prefs.manualStart(for: interval) == nil && snapshot.error == nil && snapshot.warnings.isEmpty &&
                !calls.contains(where: { $0.time >= now.addingTimeInterval(-interval.span) }) &&
                !chats.contains(where: { !$0.notes.isEmpty && ($0.modified ?? .distantFuture) >= now.addingTimeInterval(-interval.span) })
            return empty ? Amount() : nil
        }
        weekly = windowAmount(wStart, interval: .week)
        fiveHour = windowAmount(fStart, interval: .five)
        cycle = prefs.kind == .week ? weekly : fiveHour
        rows = chats.compactMap { chat in
            let row: Conversation
            switch scope {
            case .all:
                row = chat
            case .today:
                row = chat.within(midnight, now: now)
            case .weekly:
                guard let wStart else { return nil }
                row = chat.within(wStart, now: now)
            case .fiveHour:
                guard let fStart else { return nil }
                row = chat.within(fStart, now: now)
            }
            if row.calls.isEmpty && scope != .all { return nil }
            return Row(chat: row, amount: Amount(row.calls, rates:prefs.rates))
        }
        switch scope {
        case .weekly: selected = weekly ?? Amount()
        case .fiveHour: selected = fiveHour ?? Amount()
        case .today: selected = today
        case .all: selected = all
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
