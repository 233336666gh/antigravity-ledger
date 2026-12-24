import SwiftUI

struct SheetTitle: View {
    let title: String
    let icon: String
    var body: some View {
        HStack(spacing:10) {
            Image(systemName:icon).foregroundStyle(Color.inkBlue).font(.system(size:18,weight:.medium))
                .frame(width:36,height:36).background(Color.brand.opacity(0.1),in:RoundedRectangle(cornerRadius:11))
            Text(title).font(.system(size:20,weight:.semibold))
            Spacer()
        }
    }
}

private enum StartMode: String, CaseIterable, Identifiable {
    case automatic = "官方同步", upcoming = "填下次重置", manual = "指定起点"
    var id: String { rawValue }
}
struct PeriodView: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var kind: IntervalKind
    @State private var group: QuotaGroup
    @State private var mode: StartMode
    @State private var manual: Date
    @State private var upcoming: Date
    @State private var automatic: Bool
    init(store: Store, initialKind: IntervalKind? = nil) {
        self.store = store
        let prefs = store.prefs
        let selectedKind = initialKind ?? prefs.kind
        let selectedGroup = prefs.group
        let selectedKey = selectedGroup.rawValue + "-" + selectedKind.rawValue
        let selectedManual = prefs.manualStart(for: selectedKind)
        _kind = State(initialValue:selectedKind)
        _group = State(initialValue:selectedGroup)
        _mode = State(initialValue:selectedManual != nil ? .manual :
            (prefs.limits[selectedKey]?.startKind == "手动校准" && prefs.start(for: selectedKind, at: store.now) != nil ? .upcoming : .automatic))
        _manual = State(initialValue:prefs.start(for: selectedKind, at: store.now) ?? Calendar.current.startOfDay(for:Date()))
        _upcoming = State(initialValue:prefs.limits[selectedKey].flatMap { $0.end > Date() ? $0.end : nil } ?? Self.suggestion())
        _automatic = State(initialValue:prefs.automatic)
    }
    static func suggestion() -> Date { Date(timeIntervalSince1970:(Date().timeIntervalSince1970 / 3600).rounded(.down)*3600 + 3600) }
    private var key: String { group.rawValue + "-" + kind.rawValue }
    private var limit: Limit? { store.prefs.limits[key] }
    private var start: Date? {
        switch mode {
        case .manual: return manual
        case .upcoming: return Limit(end:upcoming).start(kind, now:store.now)
        case .automatic: return limit?.start(kind,now:store.now)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            SheetTitle(title:"重置时间",icon:"calendar.badge.clock")
            Text("用下次刷新时间倒推一个周期，汇总这台 Mac 上所有模型的费用。").foregroundStyle(.secondary)
            Picker("来源",selection:$mode) {
                ForEach(StartMode.allCases) { item in Text(item.rawValue).tag(item) }
            }.labelsHidden().pickerStyle(.segmented)
            if mode != .manual {
                HStack {
                    Picker("额度组",selection:$group) {
                        ForEach(QuotaGroup.allCases) { item in Text(item.label).tag(item) }
                    }.frame(width:208)
                    Spacer()
                    Picker("周期",selection:$kind) {
                        ForEach(IntervalKind.allCases) { item in Text(item.label).tag(item) }
                    }.pickerStyle(.segmented).frame(width:204)
                }
            }
            VStack(alignment:.leading,spacing:13) {
                switch mode {
                case .automatic:
                    HStack {
                        Text("Antigravity 官方额度").font(.headline)
                        Spacer()
                        if store.syncing { ProgressView().controlSize(.small) }
                        Button(store.syncing ? "正在同步" : "立即同步") { Task { await store.sync() } }.disabled(store.syncing)
                    }
                    if let issue = store.syncError {
                        Label(issue.message,systemImage:"exclamationmark.circle").foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                    }
                    if let limit, start != nil {
                        if let synced = store.prefs.lastSync, limit.startKind == "官方同步" {
                            LabeledContent("最近同步",value:stamp(synced,"M 月 d 日 HH:mm:ss"))
                        }
                        LabeledContent("下次重置", value: stamp(limit.end,"yyyy 年 M 月 d 日 HH:mm:ss"))
                        LabeledContent("时间来源",value:limit.startKind)
                        if let fraction = limit.fraction { LabeledContent("本周期额度", value: "已用 \(QuotaUsage.percent(max(0, min(1, 1 - fraction))))（剩余 \(QuotaUsage.percent(fraction))）") }
                    } else {
                        Text("暂无有效重置时间。可在 Antigravity 查看下次重置时间，切换到“填下次重置”进行校准。")
                            .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                    Toggle("启动时和运行期间自动查询官方额度",isOn:$automatic)
                    Text("通过官方 agy usage 查询，每 5 分钟及周期结束时刷新。账本不上传对话。")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                case .upcoming:
                    DatePicker("下次重置时间",selection:$upcoming,displayedComponents:[.date,.hourAndMinute]).datePickerStyle(.field)
                    Text("填写 Antigravity 显示的本地时间。账本从下次重置倒推\(kind == .week ? " 7 天" : " 5 小时")，到期后需重新同步或校准。")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if start == nil {
                        Text("请选择未来\(kind == .week ? " 7 天" : " 5 小时")内的时间。").foregroundStyle(.orange)
                    }
                    Toggle("官方同步成功后改用最新的官方时间",isOn:$automatic)
                case .manual:
                    DatePicker("上次重置时间",selection:$manual,in:...Date(),displayedComponents:[.date,.hourAndMinute]).datePickerStyle(.field)
                    HStack {
                        Button("今天零点") { manual = Calendar.current.startOfDay(for:Date()) }
                        Button("从现在开始") { manual = Date() }
                    }
                    Text("此起点会保留到下次修改。只改变本地统计范围，不会清除对话或重置官方额度。")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Divider()
                LabeledContent("统计起点",value:start.map { stamp($0,"yyyy 年 M 月 d 日 HH:mm:ss") } ?? "待同步").font(.headline)
                if let start {
                    let calls = store.snapshot.calls.filter { $0.time >= start && $0.time <= Date() }
                    LabeledContent("重置以来 · \(calls.count) 次调用",value:store.prefs.money(Amount(calls,rates:store.prefs.rates)))
                }
            }.padding(18).panel(13)
            HStack {
                Text("本地时间 · " + (TimeZone.current.abbreviation() ?? TimeZone.current.identifier)).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction).disabled(mode == .upcoming && start == nil)
            }
        }.padding(24).frame(width:544).background(Color.canvas)
        .onChange(of:key) { _,_ in
            let prefs = store.prefs
            upcoming = prefs.limits[key].flatMap { $0.end > Date() ? $0.end : nil } ?? Self.suggestion()
            manual = prefs.start(for: kind, at: store.now) ?? Calendar.current.startOfDay(for: Date())
            mode = prefs.manualStart(for: kind) != nil ? .manual :
                (prefs.limits[key]?.startKind == "手动校准" && prefs.start(for: kind, at: store.now) != nil ? .upcoming : .automatic)
        }
    }
    private func save() {
        let now = Date()
        var prefs = store.prefs
        let oldKey = prefs.key(for: kind)
        let oldManual = prefs.manualStart(for: kind)
        prefs.kind = kind; prefs.group = group
        prefs.setManualStart(nil, for: kind)
        if mode == .manual { prefs.setManualStart(min(now,manual), for: kind) }
        else {
            prefs.automatic = automatic
            if mode == .upcoming {
                guard Limit(end:upcoming).start(kind, now:now) != nil else { return }
                prefs.limits[key] = Limit(end:upcoming,startKind:"手动校准")
            }
        }
        let shouldSync = mode == .automatic && automatic && (!store.prefs.automatic || oldManual != nil || oldKey != key)
        store.prefs = prefs; store.now = now
        Task { await store.refresh(force:false) }
        if shouldSync { Task { await store.sync() } }
        dismiss()
    }
}

private struct PriceDraft {
    var input: String, read: String, write: String, output: String
    init(_ rate: Rate?) {
        input = rate.map { decimal($0.input) } ?? ""
        read = rate.map { decimal($0.read) } ?? ""
        write = rate.map { decimal($0.write) } ?? ""
        output = rate.map { decimal($0.output) } ?? ""
    }
    static func parse(_ s: String) -> Double? {
        guard let n = Double(s.trimmingCharacters(in:.whitespaces).replacingOccurrences(of:",",with:".")),
              n.isFinite, (0...1000000).contains(n) else { return nil }
        return n
    }
    var rate: Rate? {
        guard let i = Self.parse(input),let r = Self.parse(read),let w = Self.parse(write),let o = Self.parse(output) else { return nil }
        return Rate(i,r,o,w)
    }
    var blank: Bool { [input,read,write,output].allSatisfy(\.isEmpty) }
}
struct PricingView: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var exchange: String
    @State private var selected: String
    @State private var draft: [String:PriceDraft]
    let names: [String]
    init(store: Store) {
        self.store = store
        let used = store.snapshot.modelKeys
        let names = used + Set(Rate.standard.keys).union(store.prefs.rates.keys).subtracting(used).sorted()
        self.names = names
        _selected = State(initialValue:names.first ?? "")
        _exchange = State(initialValue:decimal(store.prefs.exchange))
        _draft = State(initialValue:Dictionary(uniqueKeysWithValues:names.map { key in
            (key,PriceDraft(store.prefs.rates[key] ?? Rate.standard[key]))
        }))
    }
    var body: some View {
        let invalid = draft.keys.sorted().first { name in
            guard let data = draft[name] else { return true }
            return data.rate == nil && !(Rate.standard[name] == nil && data.blank)
        }
        let fx = PriceDraft.parse(exchange) ?? 0
        VStack(alignment:.leading,spacing:18) {
            SheetTitle(title:"计价设置",icon:"slider.horizontal.3")
            HStack {
                Text("参考汇率").font(.headline)
                Spacer()
                Text("1 美元 =")
                TextField("7",text:$exchange).multilineTextAlignment(.trailing).frame(width:85)
                Text("人民币")
            }
            VStack(alignment:.leading,spacing:15) {
                Picker("模型",selection:$selected) {
                    ForEach(names,id:\.self) { key in Text(key).tag(key) }
                }
                HStack {
                    Text("美元 / 百万 Token").font(.headline)
                    Spacer()
                    Button(Rate.standard[selected] == nil ? "清空价格" : "恢复默认") {
                        draft[selected] = PriceDraft(Rate.standard[selected])
                    }.controlSize(.small)
                }
                Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:12) {
                    GridRow { entry("普通输入",\.input); entry("缓存读取",\.read) }
                    GridRow { entry("模型输出",\.output); entry("缓存写入",\.write) }
                }
                Divider()
                Text("模型输出已包含思考 Token。修改后的价格会用于该模型的所有历史记录。未知模型留空时不计入费用。")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                if let invalid { Text("请补全 \(invalid) 的四项非负单价。").foregroundStyle(.orange) }
                if fx <= 0 { Text("汇率必须是正数。").foregroundStyle(.orange) }
            }.padding(18).panel(13)
            Text("按 Google Cloud 全球标准单价估算，仅计算本地可读的 Token。工具、图像等额外费用和订阅折扣未计入。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                if let url = URL(string:"https://cloud.google.com/model-garden/pricing") { Link("查看官方价格 ↗",destination:url) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    var prefs = store.prefs
                    prefs.exchange = fx
                    for (model,edit) in draft {
                        prefs.rates[model] = edit.rate == Rate.standard[model] ? nil : edit.rate
                    }
                    store.prefs = prefs
                    Task { await store.refresh(force:false) }
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(invalid != nil || fx <= 0)
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width:554).background(Color.canvas)
    }
    @ViewBuilder private func entry(_ title: String,_ key: WritableKeyPath<PriceDraft,String>) -> some View {
        Text(title)
        TextField("待定价",text:Binding(get:{ draft[selected]?[keyPath:key] ?? "" },set:{ draft[selected]?[keyPath:key] = $0 }))
            .multilineTextAlignment(.trailing).frame(width:117)
    }
}
