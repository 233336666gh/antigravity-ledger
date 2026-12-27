import SwiftUI

private enum ModelSort: String, CaseIterable, Identifiable {
    case cost = "按费用", tokens = "按 Token", calls = "按次数"
    var id: String { rawValue }
}

private enum CacheRankSort: String, CaseIterable, Identifiable {
    case lowest = "命中率最低", highest = "命中率最高", cost = "费用最高"
    var id: String { rawValue }
}

struct StatsView: View {
    @Bindable var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var modelSort = ModelSort.cost
    @State private var cacheSort = CacheRankSort.lowest

    private var prefs: Preferences { store.prefs }

    var body: some View {
        let analytics = store.analytics
        VStack(alignment: .leading, spacing: 14) {
            header(analytics)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    kpiStrip(analytics)
                    modelSection(analytics)
                    trendSection(analytics)
                    cacheSection(analytics)
                }
                .padding(.bottom, 4)
            }
        }
        .padding(22)
        .frame(width: 860, height: 680)
        .background(Color.canvas)
    }

    private func header(_ analytics: AnalyticsReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                SheetTitle(title: "统计图表", icon: "chart.bar.xaxis")
                Picker("时间范围", selection: $store.scope) {
                    ForEach(Scope.allCases) { item in Text(item.rawValue).tag(item) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 256)
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            if store.accountFilter != .all || store.modelFilter != nil {
                HStack(spacing: 8) {
                    Text("当前筛选：").font(.caption).foregroundStyle(.secondary)
                    if store.accountFilter != .all {
                        filterChip(icon: "person.crop.circle.fill", text: store.accountFilter.label) {
                            store.accountFilter = .all
                        }
                    }
                    if let model = store.modelFilter {
                        filterChip(icon: "cpu.fill", text: model) {
                            store.modelFilter = nil
                        }
                    }
                    Spacer()
                }
            }
        }
    }

    private func filterChip(icon: String, text: String, clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 10))
                Text(text).lineLimit(1).truncationMode(.middle)
                Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.inkBlue)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Color.brand.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("点击清除此筛选")
    }

    private func kpiStrip(_ analytics: AnalyticsReport) -> some View {
        let topModel = analytics.models.first
        return HStack(spacing: 12) {
            kpiCard(
                title: "当前范围费用",
                value: prefs.money(analytics.filteredTotal),
                subtitle: "\(number(analytics.filteredTotal.count)) 次调用 · \(number(analytics.filteredTotal.tokens.total)) Token",
                valueColor: .primary
            )
            kpiCard(
                title: "总体缓存命中率",
                value: AnalyticsReport.percent(analytics.cache.overallRate),
                subtitle: "预计省 \(prefs.money(analytics.cache.savedUSD))",
                valueColor: cacheRateColor(analytics.cache.overallRate)
            )
            kpiCard(
                title: "对话平均命中率",
                value: AnalyticsReport.percent(analytics.cache.meanConversationRate),
                subtitle: "中位数 \(AnalyticsReport.percent(analytics.cache.medianConversationRate)) · \(analytics.cache.activeConversationCount) 个对话",
                valueColor: cacheRateColor(analytics.cache.meanConversationRate)
            )
            kpiCard(
                title: "使用模型数",
                value: "\(analytics.models.count) 个",
                subtitle: topModel.map { "\($0.name) \(QuotaUsage.percent($0.shareOfUSD))" } ?? "暂无调用",
                valueColor: .inkBlue
            )
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Text(value).digits(23, weight: .semibold).foregroundStyle(valueColor).lineLimit(1).minimumScaleFactor(0.75)
            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(13)
    }

    private func modelSection(_ analytics: AnalyticsReport) -> some View {
        let sortedModels = analytics.models.sorted { a, b in
            switch modelSort {
            case .cost:
                if a.amount.usd != b.amount.usd { return a.amount.usd > b.amount.usd }
                return a.amount.count > b.amount.count
            case .tokens:
                if a.amount.tokens.total != b.amount.tokens.total { return a.amount.tokens.total > b.amount.tokens.total }
                return a.amount.usd > b.amount.usd
            case .calls:
                if a.amount.count != b.amount.count { return a.amount.count > b.amount.count }
                return a.amount.usd > b.amount.usd
            }
        }
        let maxValue: Double = {
            switch modelSort {
            case .cost: return sortedModels.map(\.amount.usd).max() ?? 0
            case .tokens: return Double(sortedModels.map(\.amount.tokens.total).max() ?? 0)
            case .calls: return Double(sortedModels.map(\.amount.count).max() ?? 0)
            }
        }()
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("按模型费用统计").font(.system(size: 14, weight: .semibold))
                Text("点击模型可筛选").font(.caption).foregroundStyle(.secondary)
                if store.modelFilter != nil {
                    Button("清除筛选") { store.modelFilter = nil }.buttonStyle(.link).font(.caption)
                }
                Spacer()
                Picker("排序", selection: $modelSort) {
                    ForEach(ModelSort.allCases) { item in Text(item.rawValue).tag(item) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)
            }
            if sortedModels.isEmpty {
                Text("当前范围内暂无模型调用记录。").font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(sortedModels.enumerated()), id: \.element.id) { idx, stat in
                        let color = ModelPalette.color(for: stat.name, index: idx)
                        let active = store.modelFilter == stat.name
                        let dimmed = store.modelFilter != nil && !active
                        let rawVal: Double = {
                            switch modelSort {
                            case .cost: return stat.amount.usd
                            case .tokens: return Double(stat.amount.tokens.total)
                            case .calls: return Double(stat.amount.count)
                            }
                        }()
                        let ratio = maxValue > 0 ? min(1.0, max(0.0, rawVal / maxValue)) : 0
                        Button {
                            store.modelFilter = active ? nil : stat.name
                        } label: {
                            HStack(spacing: 10) {
                                Circle().fill(color).frame(width: 9, height: 9)
                                HStack(spacing: 4) {
                                    Text(stat.name).font(.system(size: 13, weight: active ? .semibold : .medium)).lineLimit(1)
                                    if active {
                                        Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(color)
                                    }
                                }
                                .frame(width: 150, alignment: .leading)
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(Color.secondary.opacity(0.10))
                                        if ratio > 0 {
                                            Capsule().fill(color.opacity(dimmed ? 0.3 : 0.92))
                                                .frame(width: max(4, geo.size.width * ratio))
                                        }
                                    }
                                }
                                .frame(height: 10)
                                Text(prefs.money(stat.amount))
                                    .digits(13, weight: .semibold)
                                    .frame(width: 82, alignment: .trailing)
                                Text(QuotaUsage.percent(stat.shareOfUSD))
                                    .digits(11.5).foregroundStyle(.secondary)
                                    .frame(width: 48, alignment: .trailing)
                                Text("\(number(stat.amount.count)) 次")
                                    .digits(11.5).foregroundStyle(.secondary)
                                    .frame(width: 68, alignment: .trailing)
                                Text("命中 " + AnalyticsReport.percent(stat.amount.tokens.cacheHitRate))
                                    .digits(11.5, weight: .medium)
                                    .foregroundStyle(cacheRateColor(stat.amount.tokens.cacheHitRate))
                                    .frame(width: 74, alignment: .trailing)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(active ? color.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(active ? color.opacity(0.5) : Color.clear, lineWidth: 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(dimmed ? 0.65 : 1)
                        .help(modelTooltip(stat))
                    }
                }
            }
        }
        .padding(16)
        .panel(13)
    }

    private func modelTooltip(_ stat: ModelStat) -> String {
        var lines = [
            "\(stat.name) · \(prefs.money(stat.amount, precise: true))（占总费用 \(QuotaUsage.percent(stat.shareOfUSD))）",
            "\(number(stat.amount.count)) 次调用 · \(stat.conversationCount) 个对话 · \(number(stat.amount.tokens.total)) Token",
            "缓存命中 \(AnalyticsReport.percent(stat.amount.tokens.cacheHitRate)) · 预计省 \(prefs.money(stat.amount.saved))"
        ]
        if stat.variants.count > 1 || (stat.variants.first?.name != stat.name) {
            lines.append("细分：")
            for v in stat.variants {
                lines.append("  \(v.name)：\(prefs.money(v.amount)) · \(number(v.amount.count)) 次 · 命中 \(AnalyticsReport.percent(v.amount.tokens.cacheHitRate))")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func trendSection(_ analytics: AnalyticsReport) -> some View {
        let heading: String = {
            switch store.scope {
            case .fiveHour: return "按小时费用趋势（5 小时）"
            case .today: return "按小时费用趋势（今天）"
            case .weekly: return "本周期每日费用趋势"
            case .all: return "近 14 天每日费用趋势"
            }
        }()
        let maxUSD = analytics.buckets.map(\.amount.usd).max() ?? 0
        let peakBucket = analytics.buckets.max(by: { $0.amount.usd < $1.amount.usd })
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(heading).font(.system(size: 14, weight: .semibold))
                Spacer()
                if let peak = peakBucket, peak.amount.usd > 0 {
                    Text("峰值：\(peak.detailLabel) · \(prefs.money(peak.amount))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if maxUSD <= 0 {
                Text("当前时间范围内暂无费用数据。").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 90, alignment: .center)
            } else {
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        ForEach(0..<3, id: \.self) { _ in
                            Divider().opacity(0.35)
                            Spacer()
                        }
                        Divider().opacity(0.45)
                    }
                    .padding(.bottom, 20)
                    .padding(.top, 18)

                    HStack(alignment: .bottom, spacing: analytics.buckets.count > 12 ? 6 : 10) {
                        ForEach(analytics.buckets) { bucket in
                            let ratio = maxUSD > 0 ? bucket.amount.usd / maxUSD : 0
                            let isPeak = bucket.id == peakBucket?.id && bucket.amount.usd > 0
                            VStack(spacing: 4) {
                                Text(isPeak ? prefs.money(bucket.amount) : " ")
                                    .digits(10, weight: .medium)
                                    .foregroundStyle(Color.inkBlue)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                    .frame(height: 14)
                                GeometryReader { geo in
                                    let barH = bucket.amount.usd > 0 ? max(4, geo.size.height * ratio) : 0
                                    VStack {
                                        Spacer(minLength: 0)
                                        if barH > 0 {
                                            RoundedRectangle(cornerRadius: 4)
                                                .fill(isPeak ? Color.brand : Color.brand.opacity(0.62))
                                                .frame(height: barH)
                                        } else {
                                            RoundedRectangle(cornerRadius: 2)
                                                .fill(Color.secondary.opacity(0.12))
                                                .frame(height: 2)
                                        }
                                    }
                                }
                                Text(bucket.label)
                                    .digits(10)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.65)
                                    .frame(height: 16)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .help("\(bucket.detailLabel)\n费用：\(prefs.money(bucket.amount))\n调用：\(number(bucket.amount.count)) 次\n缓存命中：\(AnalyticsReport.percent(bucket.amount.tokens.cacheHitRate))")
                        }
                    }
                }
                .frame(height: 144)
            }
        }
        .padding(16)
        .panel(13)
    }

    private func cacheSection(_ analytics: AnalyticsReport) -> some View {
        let summary = analytics.cache
        let bucketColors: [Color] = [.mintInk, .inkBlue, .brand.opacity(0.6), .orange]
        let rankedRows = analytics.conversationRows
            .filter { $0.amount.tokens.cacheHitRate != nil }
            .sorted { a, b in
                let ra = a.amount.tokens.cacheHitRate ?? -1
                let rb = b.amount.tokens.cacheHitRate ?? -1
                switch cacheSort {
                case .lowest:
                    if ra != rb { return ra < rb }
                    return a.amount.usd > b.amount.usd
                case .highest:
                    if ra != rb { return ra > rb }
                    return a.amount.usd > b.amount.usd
                case .cost:
                    if a.amount.usd != b.amount.usd { return a.amount.usd > b.amount.usd }
                    return ra > rb
                }
            }
        let topRows = Array(rankedRows.prefix(20))

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text("对话缓存命中率分布与排行").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("平均 \(AnalyticsReport.percent(summary.meanConversationRate)) · 中位 \(AnalyticsReport.percent(summary.medianConversationRate)) · 最高 \(AnalyticsReport.percent(summary.maxConversationRate)) · 最低 \(AnalyticsReport.percent(summary.minConversationRate))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            }

            if summary.activeConversationCount == 0 {
                Text("当前范围内暂无带输入 Token 的对话。").font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            } else {
                GeometryReader { geo in
                    let nonEmpty = Array(zip(summary.buckets, bucketColors)).filter { $0.0.count > 0 }
                    let width = max(0, geo.size.width - CGFloat(max(0, nonEmpty.count - 1)) * 3)
                    HStack(spacing: 3) {
                        ForEach(nonEmpty, id: \.0.id) { bucket, color in
                            Rectangle().fill(color)
                                .frame(width: max(3, width * bucket.fraction))
                                .help("\(bucket.label)：\(bucket.count) 个对话（\(QuotaUsage.percent(bucket.fraction))）")
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)

                HStack(spacing: 16) {
                    ForEach(Array(zip(summary.buckets, bucketColors)), id: \.0.id) { bucket, color in
                        HStack(spacing: 5) {
                            Circle().fill(color).frame(width: 8, height: 8)
                            Text(bucket.label).font(.caption).foregroundStyle(.secondary)
                            Text("\(bucket.count) 个").digits(12, weight: .medium)
                        }
                    }
                    Spacer()
                    Picker("排行排序", selection: $cacheSort) {
                        ForEach(CacheRankSort.allCases) { item in Text(item.rawValue).tag(item) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 248)
                }

                Divider().opacity(0.6)

                VStack(spacing: 6) {
                    ForEach(topRows) { row in
                        let rate = row.amount.tokens.cacheHitRate ?? 0
                        let color = cacheRateColor(rate)
                        HStack(spacing: 10) {
                            Text(row.chat.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.11))
                                    Capsule().fill(color.opacity(0.88))
                                        .frame(width: max(3, geo.size.width * min(1, max(0, rate))))
                                }
                            }
                            .frame(width: 150, height: 7)
                            Text(QuotaUsage.percent(rate))
                                .digits(12.5, weight: .semibold)
                                .foregroundStyle(color)
                                .frame(width: 52, alignment: .trailing)
                            Text(prefs.money(row.amount))
                                .digits(12.5)
                                .foregroundStyle(.secondary)
                                .frame(width: 76, alignment: .trailing)
                        }
                        .padding(.vertical, 2)
                        .help("缓存读取 \(number(row.amount.tokens.read)) / 总输入 \(number(row.amount.tokens.promptTokens)) · \(number(row.amount.count)) 次调用 · 预计省 \(prefs.money(row.amount.saved))")
                    }
                    if rankedRows.count > topRows.count {
                        Text("仅展示前 \(topRows.count) 个对话（共 \(rankedRows.count) 个）。")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 2)
                    }
                }
            }
        }
        .padding(16)
        .panel(13)
    }
}
