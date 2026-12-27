import SwiftUI
import UniformTypeIdentifiers

#if !TESTING
@main struct LedgerApp: App {
    var body: some Scene {
        Window("Antigravity 账本", id:"ledger") {
            Dashboard().environment(\.locale,Locale(identifier:"zh_CN")).tint(.inkBlue)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width:1040,height:700)
        .windowToolbarStyle(.unified)
        .commands { CommandGroup(replacing:.newItem) {} }
    }
}

#endif

enum Sheet: Identifiable {
    case period(IntervalKind), pricing, sharing, update, stats, detail(Row)
    var id: String {
        switch self { case .sharing: "sharing"; case .period(let k): "period-" + k.rawValue; case .pricing: "prices"; case .update: "update"; case .stats: "stats"; case .detail(let row): row.id }
    }
}
enum Order: String, CaseIterable {
    case price = "费用最高", time = "最近调用", count = "调用最多", tokens = "Token 最多", cacheHit = "缓存命中最高"
}
struct Dashboard: View {
    @State private var store = Store()
    @State private var sheet: Sheet?
    @State private var query = ""
    @State private var order = Order.price
    @State private var exportFailure = false
    @State private var expanded = false
    @State private var addingAccount = false
    @State private var newAccountName = ""
    @State private var breakdownMode = 0
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var phase
    private var prefs: Preferences { store.prefs }
    private func filtered(_ rows: [Row]) -> [Row] {
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return rows.filter { row in
            q.isEmpty || ([row.chat.title,row.id] + row.chat.models).contains { $0.localizedCaseInsensitiveContains(q) }
        }.sorted { a,b in
            if a.chat.calls.isEmpty != b.chat.calls.isEmpty { return !a.chat.calls.isEmpty }
            switch order {
            case .price: if a.value != b.value { return a.value > b.value }
            case .count: if a.amount.count != b.amount.count { return a.amount.count > b.amount.count }
            case .tokens: if a.amount.tokens.total != b.amount.tokens.total { return a.amount.tokens.total > b.amount.tokens.total }
            case .cacheHit:
                let ra = a.amount.tokens.cacheHitRate ?? -1
                let rb = b.amount.tokens.cacheHitRate ?? -1
                if ra != rb { return ra > rb }
            default: break
            }
            return (a.chat.last ?? .distantPast) > (b.chat.last ?? .distantPast)
        }
    }
    private func cycleText(for interval: IntervalKind, start: Date?, amount: Amount?) -> String {
        let src = store.source(for: interval)
        if let start {
            var parts = [stamp(start,"MM/dd HH:mm") + " 起"]
            if let amount { parts.append("\(number(amount.count)) 次调用") }
            else { parts.append(src) }
            return parts.joined(separator: "  ·  ")
        }
        if let error = store.syncError, store.prefs.automatic, amount == nil {
            return error == .denied ? "官方查询受限 · 可手动校准" : "等待官方时间 · 可手动校准"
        }
        if amount != nil {
            let state = !store.syncing && store.syncError == .denied ? "官方查询受限" : src
            return "近" + (interval == .week ? " 7 天" : " 5 小时") + "无调用 · " + state
        }
        return prefs.periodTitle(for: interval) + " · " + src
    }

    @ViewBuilder private func stats(_ report: Report) -> some View {
        let ready = store.checked != nil && store.snapshot.error == nil
        let weeklyQuota = ready ? store.quotaUsage(for: .week, report: report) : nil
        let fiveQuota = ready ? store.quotaUsage(for: .five, report: report) : nil
        HStack(spacing:14) {
            Tile(icon:"calendar",label:"周限额重置以来",value:ready ? (report.weekly.map { prefs.money($0) } ?? "待同步") : "—",
                 info:cycleText(for: .week, start: report.weeklyStart, amount: report.weekly),
                 quota:weeklyQuota,
                 featured:true,
                 action:prefs.manualWeekly == nil ? prefs.group.label : "自定义") { sheet = .period(.week) }
                .help(weeklyQuota.map { $0.detail(prefs: prefs) + " · 点击设置重置时间" } ?? ("设置周限额重置时间 · " + (store.syncError?.message ?? prefs.periodTitle(for: .week))))
            Tile(icon:"clock.arrow.circlepath",label:"5h 限额重置以来",value:ready ? (report.fiveHour.map { prefs.money($0) } ?? "待同步") : "—",
                 info:cycleText(for: .five, start: report.fiveHourStart, amount: report.fiveHour),
                 quota:fiveQuota,
                 accent:.mintInk,
                 action:prefs.manualFiveHour == nil ? "5 小时" : "自定义") { sheet = .period(.five) }
                .help(fiveQuota.map { $0.detail(prefs: prefs) + " · 点击设置重置时间" } ?? ("设置 5 小时限额重置时间 · " + (store.syncError?.message ?? prefs.periodTitle(for: .five))))
            Tile(icon:"sun.max.fill",label:"今日用量",value:ready ? prefs.money(report.today) : "—",
                 info:stamp(store.now,"M 月 d 日") + "  ·  \(number(report.today.count)) 次调用")
        }
        if ready {
            let analytics = store.analytics
            if report.selected.count > 0 || !analytics.models.isEmpty {
                VStack(alignment:.leading,spacing:12) {
                    HStack(spacing:10) {
                        Picker("视图",selection:$breakdownMode) {
                            Text("费用构成").tag(0)
                            Text("按模型").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width:168)
                        if let model = store.modelFilter {
                            Button { store.modelFilter = nil } label: {
                                HStack(spacing:4) {
                                    Text(model).lineLimit(1)
                                    Image(systemName:"xmark.circle.fill").font(.system(size:10))
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.inkBlue)
                                .padding(.horizontal,8).padding(.vertical,3)
                                .background(Color.brand.opacity(0.1),in:Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("点击清除模型筛选")
                        }
                        Spacer()
                        Button { sheet = .stats } label: {
                            Label("详细图表",systemImage:"chart.bar.xaxis")
                                .font(.system(size:12,weight:.medium))
                                .foregroundStyle(Color.inkBlue)
                        }
                        .buttonStyle(.plain)
                        .help("打开详细统计图表（⌘I）")
                    }
                    if breakdownMode == 0 {
                        Breakdown(amount:report.selected,prefs:prefs,heading:store.scope.rawValue + "费用构成")
                    } else {
                        ModelBreakdownBar(models:analytics.models,prefs:prefs,selectedModel:$store.modelFilter)
                    }
                }
                .padding(.horizontal,20).padding(.vertical,14).panel()
            }
        }
    }
    var body: some View {
        let report = store.report
        let rows = filtered(report.rows)
        let archives = rows.filter { $0.chat.calls.isEmpty && $0.chat.notes.contains("旧版 .pb 无用量明细") }
        let hidden = query.isEmpty && !archives.isEmpty && archives.count < rows.count
        let visible = hidden && !expanded ? rows.filter { !$0.chat.notes.contains("旧版 .pb 无用量明细") || !$0.chat.calls.isEmpty } : rows
        VStack(spacing:15) {
            stats(report)
            if store.isSharingActive { PartnerLine(store:store) { sheet = .sharing } }
            else if let issue = store.defaultShareIssue {
                if issue == .notFound && ShareFolder.defaultInviteURL != nil {
                    let message: String = {
                        if store.waitingForDefaultShare {
                            return "正在等待 iCloud 共享目录「antigravity 统计」同步，完成后将自动连接…"
                        }
                        if store.repairedUnsharedDefaultFolder {
                            return "已自动清理未共享的本地「antigravity 统计」冲突文件夹（已移入废纸篓），点右侧「一键加入共享」重新加入真正的 iCloud 共享。"
                        }
                        return "尚未加入默认共享目录「antigravity 统计」，点右侧一键加入后会自动连接。"
                    }()
                    HStack(spacing: 10) {
                        Image(systemName: "icloud.and.arrow.down")
                            .foregroundStyle(Color.inkBlue)
                        Text(message)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("一键加入共享") { store.openDefaultShareInvite() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button("手动设置") { sheet = .sharing }
                            .buttonStyle(.link)
                        Button {
                            store.dismissDefaultShareIssue()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("忽略提示")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .panel(12)
                } else if issue == .notShared && ShareFolder.defaultInviteURL != nil {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.questionmark")
                            .foregroundStyle(.orange)
                        Text(issue.message)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("在访达中查看") {
                            NSWorkspace.shared.activateFileViewerSelecting([ShareFolder.defaultURL])
                        }
                        .buttonStyle(.link)
                        Button("一键加入共享") { store.openDefaultShareInvite() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        Button {
                            store.dismissDefaultShareIssue()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("忽略提示")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .panel(12)
                } else {
                    HStack(spacing: 10) {
                        Image(systemName: issue == .permission ? "exclamationmark.lock.fill" : "folder.badge.questionmark")
                            .foregroundStyle(.orange)
                        Text(issue.message)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button("去处理") { sheet = .sharing }
                            .buttonStyle(.link)
                        Button {
                            store.dismissDefaultShareIssue()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("忽略提示")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .panel(12)
                }
            }
            if let error = store.snapshot.error ?? store.snapshot.warnings.first ?? store.hookError {
                Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).frame(maxWidth:.infinity,alignment:.leading)
            }
            if report.all.missing > 0 {
                Button("* 有 \(report.all.missing) 次调用缺少单价，暂未计入费用。点此设置单价。") { sheet = .pricing }
                    .buttonStyle(.link).frame(maxWidth:.infinity,alignment:.leading)
            }
            if case .available(let info) = store.updateState {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").foregroundStyle(Color.inkBlue)
                    Text("发现新版本 v\(info.version)")
                        .font(.callout.weight(.medium)).foregroundStyle(Color.inkBlue)
                    Spacer()
                    if info.isReleaseAsset {
                        Button("一键更新") {
                            sheet = .update
                            Task { await store.downloadUpdate(info) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        Button("查看更新") { sheet = .update }
                            .buttonStyle(.link)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            } else if case .readyToRestart(let info, _, _) = store.updateState {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.mintInk)
                    Text("新版本 v\(info.version) 已准备就绪")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Button("立即重启并更新") {
                        store.restartAndApplyUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color.mintInk.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
            VStack(spacing:0) {
                filters(rows)
                columns
                if rows.isEmpty { empty(report) }
                else {
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(visible) { row in
                                let acc = prefs.accountSummary(for: row.chat, events: store.accountEvents)
                                ChatRow(row:row,prefs:prefs,accountLabel:acc,availableAccounts:store.availableAccounts,
                                        onAssignAccount:{ store.assignConversation(row.id, to: $0) }) { sheet = .detail(row) }
                                if row.id != visible.last?.id || (hidden && !expanded) { Divider().padding(.horizontal,20).opacity(0.6) }
                            }
                            if hidden {
                                Button {
                                    expanded.toggle()
                                } label: {
                                    HStack(spacing:9) {
                                        Image(systemName:"archivebox").frame(width:34)
                                        Text(expanded ? "收起旧版对话" : "查看 \(archives.count) 条旧版对话")
                                        Text("无用量明细，未计入费用").foregroundStyle(.secondary)
                                        Spacer()
                                        Image(systemName:expanded ? "chevron.up" : "chevron.down").font(.caption)
                                    }.font(.system(size:12)).foregroundStyle(.secondary).padding(.horizontal,20).frame(height:44).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                Divider().opacity(0.55)
                HStack(spacing:8) {
                    let missing = rows.filter { $0.chat.calls.isEmpty }.count
                    let usable = rows.count - missing
                    let rates = rows.compactMap { $0.amount.tokens.cacheHitRate }
                    let meanRate: Double? = rates.isEmpty ? nil : rates.reduce(0, +) / Double(rates.count)
                    Text("\(usable) 个对话" + (missing > 0 ? "  ·  \(missing) 条无用量明细" : "") + (meanRate != nil ? "  ·  对话平均命中 \(AnalyticsReport.percent(meanRate))" : ""))
                    Spacer()
                    Text("列表合计")
                    let total = Amount(rows.flatMap(\.chat.calls),rates:prefs.rates)
                    let noWindowStart = (store.scope == .weekly && report.weeklyStart == nil) || (store.scope == .fiveHour && report.fiveHourStart == nil)
                    Text(usable == 0 && (store.snapshot.error != nil || noWindowStart || !rows.isEmpty) ? "—" : prefs.money(total)).digits(14,weight:.semibold).foregroundStyle(.primary)
                }.font(.system(size:12)).foregroundStyle(.secondary).padding(.horizontal,20).frame(height:42)
            }.frame(maxHeight:.infinity).panel()
            HStack(spacing:6) {
                Image(systemName:"info.circle")
                Text("按 API 单价估算，含子任务  ·  1 美元 ≈ \(decimal(prefs.exchange)) 元")
                Button("计价设置") { sheet = .pricing }.buttonStyle(.link)
                if let current = store.currentAccount {
                    Text("·  当前账号：\(current)").lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Circle().fill(store.snapshot.error == nil ? Color.mintInk : Color.orange).frame(width:7,height:7)
                Text(store.checked.map { "本地更新于 " + stamp($0,"HH:mm:ss") } ?? "正在读取本地记录")
            }.font(.system(size:12)).foregroundStyle(.secondary).padding(.horizontal,3)
        }
        .padding(.horizontal,23).padding(.top,15).padding(.bottom,15)
        .frame(minWidth:890,minHeight:590)
        .background(Color.canvas)
        .toolbar {
            ToolbarItem(placement:.primaryAction) {
                Menu {
                    Button { store.accountFilter = .all } label: {
                        if store.accountFilter == .all { Label("全部账号", systemImage: "checkmark") }
                        else { Text("全部账号") }
                    }
                    let accounts = store.availableAccounts
                    if !accounts.isEmpty || store.unassignedConversationCount > 0 { Divider() }
                    ForEach(accounts, id: \.self) { name in
                        let title = name == store.currentAccount ? "\(name)（当前）" : name
                        Button { store.accountFilter = .account(name) } label: {
                            if store.accountFilter == .account(name) { Label(title, systemImage: "checkmark") }
                            else { Text(title) }
                        }
                    }
                    if store.unassignedConversationCount > 0 {
                        let label = "未归类（\(store.unassignedConversationCount)）"
                        Button { store.accountFilter = .unassigned } label: {
                            if store.accountFilter == .unassigned { Label(label, systemImage: "checkmark") }
                            else { Text(label) }
                        }
                    }
                    Divider()
                    if let active = store.currentAccount, store.unassignedConversationCount > 0 {
                        Button("将未归类对话归入 \(active)") { store.assignUnassignedToCurrent() }
                    }
                    Button("添加账号标签…") {
                        newAccountName = ""
                        addingAccount = true
                    }
                    Divider()
                    if store.hookInstalled {
                        Text("✓ 自动追踪钩子已启用（PreInvocation）")
                        Button("停用账号追踪钩子") { store.uninstallAccountHook() }
                    } else {
                        Button("启用账号追踪钩子（精确记录每次调用）") { store.installAccountHook() }
                    }
                } label: {
                    Label(store.accountFilter.label, systemImage: store.accountFilter == .all ? "person.crop.circle" : "person.crop.circle.fill")
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .frame(maxWidth: 160)
                }
                .help("按账号筛选用量")
            }
            ToolbarItem(placement:.primaryAction) {
                Menu {
                    Button { store.modelFilter = nil } label: {
                        if store.modelFilter == nil { Label("全部模型", systemImage: "checkmark") }
                        else { Text("全部模型") }
                    }
                    let models = store.availableModels
                    if !models.isEmpty { Divider() }
                    ForEach(models, id: \.self) { name in
                        Button { store.modelFilter = name } label: {
                            if store.modelFilter == name { Label(name, systemImage: "checkmark") }
                            else { Text(name) }
                        }
                    }
                } label: {
                    Label(store.modelFilter ?? "全部模型", systemImage: store.modelFilter == nil ? "cpu" : "cpu.fill")
                        .labelStyle(.titleAndIcon)
                        .lineLimit(1)
                        .frame(maxWidth: 150)
                }
                .help("按模型筛选用量")
            }
            ToolbarItem(placement:.primaryAction) {
                Picker("币种",selection:$store.prefs.cny) {
                    Text("¥ 人民币").tag(true)
                    Text("$ 美元").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width:156)
            }
            ToolbarItem(placement:.primaryAction) {
                Button { sheet = .sharing } label: {
                    Label("双人共享",systemImage:store.isSharingActive ? "person.2.fill" : "person.2").labelStyle(.titleAndIcon)
                }.help("双人共享")
            }
            ToolbarItemGroup(placement:.primaryAction) {
                ToolButton(icon:"arrow.clockwise",label:"刷新本地数据",active:store.loading) {
                    Task { await store.refresh() }
                    if store.prefs.automatic && (store.prefs.manualWeekly == nil || store.prefs.manualFiveHour == nil) {
                        Task { await store.sync() }
                    }
                }.keyboardShortcut("r")
                ToolButton(icon:"chart.bar.xaxis",label:"统计图表") { sheet = .stats }.keyboardShortcut("i")
                ToolButton(icon:"calendar.badge.clock",label:"重置时间") { sheet = .period(.week) }
                ToolButton(icon:store.hasUpdate ? "arrow.down.circle.fill" : "arrow.down.circle",label:store.hasUpdate ? "发现新版本" : "检查更新") { sheet = .update }
                ToolButton(icon:"gearshape",label:"计价设置") { sheet = .pricing }.keyboardShortcut(",")
            }
        }
        .sheet(item:$sheet) { sheet in
            switch sheet {
            case .sharing: ShareView(store:store)
            case .period(let kind): PeriodView(store:store, initialKind:kind)
            case .pricing: PricingView(store:store)
            case .update: UpdateView(store:store)
            case .stats: StatsView(store:store)
            case .detail(let row):
                Details(row:row,prefs:prefs,scope:store.scope,
                        accountLabel:prefs.accountSummary(for: row.chat, events: store.accountEvents),
                        availableAccounts:store.availableAccounts,
                        onAssignAccount:{ store.assignConversation(row.id, to: $0) })
            }
        }
        .alert("添加账号标签", isPresented: $addingAccount) {
            TextField("例如：user@gmail.com 或 备用账号", text: $newAccountName)
            Button("取消", role: .cancel) {}
            Button("添加") {
                let name = newAccountName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { store.addAccount(name) }
            }
        } message: {
            Text("添加后可在对话右键菜单或详情页中将对话归类到该账号。")
        }
        .task {
            while !Task.isCancelled {
                await store.tick()
                do { try await Task.sleep(for:.seconds(30)) } catch { break }
            }
        }
        .onChange(of:phase) { _,new in
            if new == .active { Task { await store.tick() } }
        }
        .alert("无法写入 CSV 文件",isPresented:$exportFailure) { Button("好") {} }
    }

    @ViewBuilder private func empty(_ report: Report) -> some View {
        let isWeekly = store.scope == .weekly
        let isFive = store.scope == .fiveHour
        let noStart = (isWeekly && report.weeklyStart == nil) || (isFive && report.fiveHourStart == nil)
        let activeAmount = isFive ? report.fiveHour : report.weekly
        VStack(spacing:10) {
            Spacer()
            if store.checked == nil { ProgressView() }
            else {
                Image(systemName:noStart ? "calendar.badge.clock" : query.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass")
                    .font(.system(size:30)).foregroundStyle(.secondary)
                Text(noStart ? "尚未取得本次重置时间" : (query.isEmpty ? "此范围内没有调用记录" : "未找到匹配的对话"))
                    .font(.headline)
                if noStart {
                    if activeAmount != nil { Text("整个可能的周期内均无本地调用，费用为零。").foregroundStyle(.secondary) }
                    if let error = store.syncError { Text(error.message).foregroundStyle(.secondary) }
                    Button("同步或设置重置时间") { sheet = .period(isFive ? .five : .week) }
                } else if !query.isEmpty { Button("清除搜索") { query = "" } }
                else if store.accountFilter != .all { Button("查看全部账号") { store.accountFilter = .all } }
                else if store.modelFilter != nil { Button("查看全部模型") { store.modelFilter = nil } }
                else if store.scope != .all { Button("查看全部对话") { store.scope = .all } }
            }
            Spacer()
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private func filters(_ rows: [Row]) -> some View {
        HStack(spacing:14) {
            Text("对话明细").font(.system(size:17,weight:.semibold))
            Picker("时间",selection:$store.scope) {
                ForEach(Scope.allCases) { item in Text(item.rawValue).tag(item) }
            }.pickerStyle(.segmented).labelsHidden().frame(width:268)
            Spacer(minLength:4)
            HStack(spacing:5) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索对话或模型",text:$query).textFieldStyle(.plain).focused($focused)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain).accessibilityLabel("清除搜索")
                }
            }.padding(.horizontal,9).frame(width:180,height:29).background(.secondary.opacity(0.09),in:RoundedRectangle(cornerRadius:8))
            Menu {
                Picker("排序",selection:$order) { ForEach(Order.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
            } label: { Image(systemName:"arrow.up.arrow.down").frame(width:22,height:26) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("排序 · " + order.rawValue).accessibilityLabel("对话排序")
            ToolButton(icon:"square.and.arrow.up",label:"导出当前列表为 CSV") { export(rows) }.disabled(rows.isEmpty)
        }.padding(.horizontal,20).frame(height:62)
    }
    private var columns: some View {
        HStack(spacing:12) {
            Text("对话 / 模型").frame(maxWidth:.infinity,alignment:.leading)
            column("最近调用",.time,126,.leading)
            column("调用次数",.count,68,.trailing)
            column("Token 总量",.tokens,104,.trailing)
            column("缓存命中",.cacheHit,76,.trailing)
            column("估算费用",.price,108,.trailing)
            Color.clear.frame(width:14)
        }.font(.system(size:12,weight:.medium)).foregroundStyle(.secondary)
            .padding(.horizontal,20).frame(height:32).background(.secondary.opacity(0.055))
    }
    private func column(_ name: String, _ sort: Order, _ width: CGFloat, _ align: Alignment) -> some View {
        Button { order = sort } label: {
            HStack(spacing:3) {
                Text(name)
                if sort == order { Image(systemName:"arrow.down").font(.system(size:10,weight:.bold)) }
            }.frame(width:width,alignment:align).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func export(_ rows: [Row]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Antigravity-" + store.scope.rawValue + "-" + stamp(store.now,"yyyyMMdd-HHmm") + ".csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try CSV.make(rows,prefs:prefs).write(to:url,atomically:true,encoding:.utf8) }
        catch { exportFailure = true }
    }
}

enum CSV {
    static func make(_ rows: [Row], prefs: Preferences) -> String {
        func field(_ text: String) -> String {
            let safe = "=+-@\t\r\n".contains(text.first ?? " ") ? "'" + text : text
            return "\"" + safe.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        var result = "\u{feff}对话,编号,模型,最近调用（本地时间）,次数,输入,缓存读取,缓存写入,输出（含思考）,思考,估算美元,估算人民币,参考汇率,缓存命中率,备注\r\n"
        for row in rows {
            let a = row.amount, t = a.tokens, c = row.chat
            let known = a.count > 0 && a.hasPrice
            let notes = c.notes + (a.missing > 0 ? ["\(a.missing) 次未计价"] : [])
            let hitRate = t.cacheHitRate.map { String(format:"%.1f%%", $0 * 100) } ?? ""
            var line = [field(c.title),field(c.id),field(c.models.joined(separator:" / ")),c.calls.last.map { stamp($0.time,"yyyy-MM-dd HH:mm:ss") } ?? ""]
            line += [a.count,t.input,t.read,t.write,t.output,t.thinking].map { a.count == 0 ? "" : String($0) }
            line += [known ? String(format:"%.10f",a.usd) : "",known ? String(format:"%.10f",a.usd*prefs.exchange) : "",decimal(prefs.exchange),hitRate,field(notes.joined(separator:" · "))]
            result += line.joined(separator:",") + "\r\n"
        }
        return result
    }
}

struct ChatRow: View {
    let row: Row
    let prefs: Preferences
    var accountLabel: String? = nil
    var availableAccounts: [String] = []
    var onAssignAccount: (String?) -> Void = { _ in }
    let select: () -> Void
    @State private var hover = false
    var body: some View {
        let chat = row.chat
        let empty = chat.calls.isEmpty
        let tint: Color = empty ? .secondary : .inkBlue
        Button(action:select) {
            HStack(spacing:12) {
                HStack(spacing:11) {
                    Image(systemName:empty ? "archivebox" : (chat.children > 0 ? "bubble.left.and.bubble.right.fill" : "bubble.left.fill"))
                        .font(.system(size:15)).foregroundStyle(tint)
                        .frame(width:34,height:34).background(tint.opacity(0.095),in:RoundedRectangle(cornerRadius:10))
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing:6) {
                            Text(chat.title).font(.system(size:14,weight:.medium)).lineLimit(1)
                            if chat.children > 0 {
                                Text("\(chat.children) 个子任务").font(.system(size:10,weight:.medium)).foregroundStyle(Color.inkBlue)
                                    .padding(.horizontal,5).padding(.vertical,2).background(Color.brand.opacity(0.08),in:RoundedRectangle(cornerRadius:5)).fixedSize()
                            }
                            if let accountLabel {
                                Text(accountLabel).font(.system(size:10,weight:.medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal,5).padding(.vertical,2).background(.secondary.opacity(0.1),in:RoundedRectangle(cornerRadius:5))
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Text(empty ? (chat.notes.first ?? "暂无明细") : chat.models.joined(separator:" · "))
                            .font(.system(size:11.5)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Text(chat.calls.last.map { stamp($0.time,"MM/dd  HH:mm:ss") } ?? "—")
                    .digits(12.5).foregroundStyle(.secondary).frame(width:126,alignment:.leading)
                Text(empty ? "—" : number(row.amount.count)).digits().frame(width:68,alignment:.trailing)
                Text(empty ? "—" : number(row.amount.tokens.total)).digits().frame(width:104,alignment:.trailing)
                let hitRate = row.amount.tokens.cacheHitRate
                Text(empty ? "—" : AnalyticsReport.percent(hitRate))
                    .digits(12.5, weight: hitRate != nil ? .medium : .regular)
                    .foregroundStyle(empty ? Color.secondary : cacheRateColor(hitRate))
                    .frame(width:76,alignment:.trailing)
                    .help(hitRate != nil ? "缓存读取 \(number(row.amount.tokens.read)) / 总输入 \(number(row.amount.tokens.promptTokens)) · 缓存省约 \(prefs.money(row.amount.saved))" : "无输入 Token")
                Text(empty ? "无法计价" : prefs.money(row.amount)).digits(empty ? 12 : 15,weight:empty ? .regular : .semibold)
                    .foregroundStyle(empty ? Color.secondary : .primary).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width:108,alignment:.trailing)
                Image(systemName:"chevron.right").font(.system(size:11,weight:.medium))
                    .foregroundStyle(hover ? .inkBlue : Color.secondary.opacity(0.6)).frame(width:14)
            }
            .padding(.horizontal,20).frame(height:62).contentShape(Rectangle())
            .background(hover ? Color.brand.opacity(0.055) : Color.clear)
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .contextMenu {
            Menu("归属账号") {
                ForEach(availableAccounts, id: \.self) { name in
                    Button { onAssignAccount(name) } label: {
                        if accountLabel == name { Label(name, systemImage: "checkmark") }
                        else { Text(name) }
                    }
                }
                if !availableAccounts.isEmpty { Divider() }
                Button("清除归属（未归类）") { onAssignAccount(nil) }
            }
        }
    }
}
