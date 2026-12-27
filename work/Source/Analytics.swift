import Foundation

struct ModelVariantStat: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let amount: Amount
}

struct ModelStat: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let amount: Amount
    let shareOfUSD: Double
    let shareOfCalls: Double
    let conversationCount: Int
    let variants: [ModelVariantStat]
}

struct TimeBucketStat: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let detailLabel: String
    let start: Date
    let amount: Amount
}

struct CacheBucket: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let count: Int
    let fraction: Double
}

struct CacheSummary: Equatable, Sendable {
    let overallRate: Double?
    let meanConversationRate: Double?
    let medianConversationRate: Double?
    let minConversationRate: Double?
    let maxConversationRate: Double?
    let activeConversationCount: Int
    let buckets: [CacheBucket]
    let savedUSD: Double
}

struct AnalyticsReport: Sendable {
    let total: Amount
    let models: [ModelStat]
    let filteredTotal: Amount
    let buckets: [TimeBucketStat]
    let isHourly: Bool
    let cache: CacheSummary
    let conversationRows: [Row]

    static func percent(_ rate: Double?) -> String {
        rate.map { QuotaUsage.percent($0) } ?? "—"
    }

    init(
        _ snapshot: Snapshot,
        prefs: Preferences,
        now: Date,
        scope: Scope,
        accountFilter: AccountFilter = .all,
        modelFilter: String? = nil,
        events: AccountEventIndex = .empty,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let baseReport = Report(
            snapshot,
            prefs: prefs,
            now: now,
            scope: scope,
            accountFilter: accountFilter,
            modelFilter: nil,
            events: events,
            calendar: calendar
        )
        let filteredReport = modelFilter == nil
            ? baseReport
            : Report(
                snapshot,
                prefs: prefs,
                now: now,
                scope: scope,
                accountFilter: accountFilter,
                modelFilter: modelFilter,
                events: events,
                calendar: calendar
            )

        let baseCalls = baseReport.rows.flatMap(\.chat.calls)
        let baseTotal = Amount(baseCalls, rates: prefs.rates)
        total = baseTotal

        let filteredCalls = filteredReport.rows.flatMap(\.chat.calls)
        let filteredAmount = Amount(filteredCalls, rates: prefs.rates)
        filteredTotal = filteredAmount
        conversationRows = filteredReport.rows

        // Aggregate models from baseReport (unfiltered by modelFilter) so users can always compare & switch.
        var modelCalls: [String: [Call]] = [:]
        var modelConvIDs: [String: Set<String>] = [:]
        for row in baseReport.rows {
            for call in row.chat.calls {
                let key = Rate.key(call.model)
                modelCalls[key, default: []].append(call)
                modelConvIDs[key, default: []].insert(row.id)
            }
        }
        models = modelCalls.map { key, calls in
            let amount = Amount(calls, rates: prefs.rates)
            let byVariant = Dictionary(grouping: calls, by: \.model)
            let variants = byVariant.map { name, vCalls in
                ModelVariantStat(name: name, amount: Amount(vCalls, rates: prefs.rates))
            }.sorted { a, b in
                if a.amount.usd != b.amount.usd { return a.amount.usd > b.amount.usd }
                if a.amount.count != b.amount.count { return a.amount.count > b.amount.count }
                return a.name < b.name
            }
            let usdShare = baseTotal.usd > 0 ? amount.usd / baseTotal.usd : 0
            let callShare = baseTotal.count > 0 ? Double(amount.count) / Double(baseTotal.count) : 0
            return ModelStat(
                name: key,
                amount: amount,
                shareOfUSD: usdShare,
                shareOfCalls: callShare,
                conversationCount: modelConvIDs[key]?.count ?? 0,
                variants: variants
            )
        }.sorted { a, b in
            if a.amount.usd != b.amount.usd { return a.amount.usd > b.amount.usd }
            if a.amount.count != b.amount.count { return a.amount.count > b.amount.count }
            return a.name < b.name
        }

        // Build time buckets from filteredCalls.
        let hourly = (scope == .today || scope == .fiveHour)
        isHourly = hourly
        let dfLabel = DateFormatter()
        dfLabel.calendar = calendar
        dfLabel.timeZone = calendar.timeZone
        dfLabel.locale = Locale(identifier: "zh_CN")

        let dfDetail = DateFormatter()
        dfDetail.calendar = calendar
        dfDetail.timeZone = calendar.timeZone
        dfDetail.locale = Locale(identifier: "zh_CN")

        func floorHour(_ date: Date) -> Date {
            let comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
            return calendar.date(from: comps) ?? date
        }

        var bucketStarts: [Date] = []
        switch scope {
        case .fiveHour:
            let endHour = floorHour(now)
            let startHour: Date
            if let ws = filteredReport.fiveHourStart {
                let candidate = floorHour(ws)
                let earliest = calendar.date(byAdding: .hour, value: -5, to: endHour) ?? candidate
                startHour = max(candidate, earliest)
            } else {
                startHour = calendar.date(byAdding: .hour, value: -5, to: endHour) ?? endHour
            }
            var cur = startHour
            while cur <= endHour && bucketStarts.count < 6 {
                bucketStarts.append(cur)
                guard let next = calendar.date(byAdding: .hour, value: 1, to: cur) else { break }
                cur = next
            }
            if bucketStarts.isEmpty { bucketStarts = [endHour] }
            dfLabel.dateFormat = "HH:00"
            dfDetail.dateFormat = "M/d HH:00"
        case .today:
            let dayStart = calendar.startOfDay(for: now)
            let endHour = floorHour(now)
            var cur = dayStart
            while cur <= endHour && bucketStarts.count < 24 {
                bucketStarts.append(cur)
                guard let next = calendar.date(byAdding: .hour, value: 1, to: cur) else { break }
                cur = next
            }
            if bucketStarts.isEmpty { bucketStarts = [dayStart] }
            dfLabel.dateFormat = "HH"
            dfDetail.dateFormat = "M/d HH:00"
        case .weekly:
            let endDay = calendar.startOfDay(for: now)
            let startDay: Date
            if let ws = filteredReport.weeklyStart {
                let candidate = calendar.startOfDay(for: ws)
                let earliest = calendar.date(byAdding: .day, value: -7, to: endDay) ?? candidate
                startDay = max(candidate, earliest)
            } else {
                startDay = calendar.date(byAdding: .day, value: -6, to: endDay) ?? endDay
            }
            var cur = startDay
            while cur <= endDay && bucketStarts.count < 8 {
                bucketStarts.append(cur)
                guard let next = calendar.date(byAdding: .day, value: 1, to: cur) else { break }
                cur = next
            }
            if bucketStarts.isEmpty { bucketStarts = [endDay] }
            dfLabel.dateFormat = "M/d"
            dfDetail.dateFormat = "yyyy/M/d"
        case .all:
            let endDay = calendar.startOfDay(for: now)
            let startDay = calendar.date(byAdding: .day, value: -13, to: endDay) ?? endDay
            var cur = startDay
            while cur <= endDay && bucketStarts.count < 14 {
                bucketStarts.append(cur)
                guard let next = calendar.date(byAdding: .day, value: 1, to: cur) else { break }
                cur = next
            }
            if bucketStarts.isEmpty { bucketStarts = [endDay] }
            dfLabel.dateFormat = "M/d"
            dfDetail.dateFormat = "yyyy/M/d"
        }

        let unit: Calendar.Component = hourly ? .hour : .day
        let keyedCalls: [Date: [Call]] = Dictionary(grouping: filteredCalls) { call in
            hourly ? floorHour(call.time) : calendar.startOfDay(for: call.time)
        }
        buckets = bucketStarts.map { start in
            let next = calendar.date(byAdding: unit, value: 1, to: start) ?? start.addingTimeInterval(hourly ? 3600 : 86400)
            let matched = keyedCalls[start] ?? []
            let detail: String
            if hourly {
                let endStr = dfLabel.string(from: next)
                detail = "\(dfDetail.string(from: start))–\(scope == .today ? endStr + ":00" : endStr)"
            } else {
                detail = dfDetail.string(from: start)
            }
            return TimeBucketStat(
                id: String(Int(start.timeIntervalSince1970)),
                label: dfLabel.string(from: start),
                detailLabel: detail,
                start: start,
                amount: Amount(matched, rates: prefs.rates)
            )
        }

        // Compute cache hit rate summary across conversations in filteredReport.
        let rates = filteredReport.rows.compactMap { $0.amount.tokens.cacheHitRate }.sorted()
        let activeCount = rates.count
        let meanRate: Double? = activeCount > 0 ? rates.reduce(0, +) / Double(activeCount) : nil
        let medianRate: Double? = {
            guard activeCount > 0 else { return nil }
            let mid = activeCount / 2
            return activeCount.isMultiple(of: 2) ? (rates[mid - 1] + rates[mid]) / 2.0 : rates[mid]
        }()
        var b90 = 0, b70 = 0, b50 = 0, bLow = 0
        for r in rates {
            if r >= 0.9 { b90 += 1 }
            else if r >= 0.7 { b70 += 1 }
            else if r >= 0.5 { b50 += 1 }
            else { bLow += 1 }
        }
        let denom = Double(max(1, activeCount))
        let cacheBuckets = [
            CacheBucket(id: "90", label: "≥90%", count: b90, fraction: activeCount > 0 ? Double(b90) / denom : 0),
            CacheBucket(id: "70", label: "70%–90%", count: b70, fraction: activeCount > 0 ? Double(b70) / denom : 0),
            CacheBucket(id: "50", label: "50%–70%", count: b50, fraction: activeCount > 0 ? Double(b50) / denom : 0),
            CacheBucket(id: "low", label: "<50%", count: bLow, fraction: activeCount > 0 ? Double(bLow) / denom : 0)
        ]
        cache = CacheSummary(
            overallRate: filteredAmount.tokens.cacheHitRate,
            meanConversationRate: meanRate,
            medianConversationRate: medianRate,
            minConversationRate: rates.first,
            maxConversationRate: rates.last,
            activeConversationCount: activeCount,
            buckets: cacheBuckets,
            savedUSD: filteredAmount.saved
        )
    }
}
