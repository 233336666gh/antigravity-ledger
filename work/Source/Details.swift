import SwiftUI

private enum Grouping: String, CaseIterable {
    case turn = "按轮次", task = "按任务", call = "逐次调用"
}
struct Details: View {
    let row: Row
    let prefs: Preferences
    let scope: Scope
    var accountLabel: String? = nil
    var availableAccounts: [String] = []
    var onAssignAccount: (String?) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var grouping = Grouping.turn
    private struct SectionRow: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        var calls: [Call]
    }
    private var sections: [SectionRow] {
        let chat = row.chat
        switch grouping {
        case .turn:
            let groups = Dictionary(grouping:chat.calls) { chat.turn($0.time) }
            var keys = Set(groups.keys)
            if scope == .all { keys.formUnion(chat.turns.indices.map { $0+1 }) }
            return keys.sorted().map { index in
                SectionRow(id:String(index),title:index == 0 ? "未分轮次" : "第 \(index) 轮",
                           subtitle:index == 0 ? "后台调用" : stamp(chat.turns[index-1],"MM/dd HH:mm:ss"),calls:groups[index] ?? [])
            }
        case .task:
            let groups = Dictionary(grouping:chat.calls,by:\.source)
            return groups.map { key,calls in SectionRow(id:key,title:calls.first?.agent ?? "子任务",
                      subtitle:calls.first?.model ?? "",calls:calls) }.sorted {
                if $0.id == chat.id { return $1.id != chat.id }
                if $1.id == chat.id { return false }
                return ($0.calls.first?.time ?? .distantPast) < ($1.calls.first?.time ?? .distantPast)
            }
        case .call:
            return chat.calls.map { call in
                SectionRow(id:call.id,title:stamp(call.time,"MM/dd HH:mm:ss"),subtitle:call.agent,calls:[call])
            }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:6) {
                    Text(row.chat.title).font(.title2.bold()).lineLimit(1).textSelection(.enabled)
                    HStack(spacing:8) {
                        let model = row.chat.models.joined(separator:", ")
                        Text(scope.rawValue + "  ·  " + (model.isEmpty ? String(row.id.prefix(8)) : model)).foregroundStyle(.secondary).lineLimit(1)
                        Menu {
                            Button { onAssignAccount(nil) } label: {
                                if accountLabel == nil { Label("未归类（自动）", systemImage: "checkmark") }
                                else { Text("未归类（自动）") }
                            }
                            if !availableAccounts.isEmpty { Divider() }
                            ForEach(availableAccounts, id: \.self) { name in
                                Button { onAssignAccount(name) } label: {
                                    if accountLabel == name { Label(name, systemImage: "checkmark") }
                                    else { Text(name) }
                                }
                            }
                        } label: {
                            Label(accountLabel ?? "未归类", systemImage: "person.crop.circle")
                                .font(.caption)
                                .foregroundStyle(accountLabel == nil ? Color.secondary : Color.inkBlue)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("修改此对话归属的账号")
                    }
                }
                Spacer()
                if row.amount.count > 0 {
                    Text(prefs.money(row.amount,precise:true)).digits(22,weight:.semibold).textSelection(.enabled)
                }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if !row.chat.notes.isEmpty {
                Label(row.chat.notes.joined(separator:" · "),systemImage:"info.circle").foregroundStyle(.secondary)
            }
            if row.chat.calls.isEmpty {
                Text("本机没有可读取的调用用量，这条对话未计入汇总。").padding(.vertical)
                if let date = row.chat.modified { Text("最后修改于 " + stamp(date,"yyyy 年 M 月 d 日 HH:mm")) }
                Text(row.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                VStack(alignment:.leading,spacing:13) {
                    Breakdown(amount:row.amount,prefs:prefs)
                    HStack {
                        Text("\(row.amount.count) 次调用  ·  \(number(row.amount.tokens.total)) Token")
                        if let rate = row.amount.tokens.cacheHitRate {
                            Text("·  命中 \(QuotaUsage.percent(rate))（省约 \(prefs.money(row.amount.saved))）")
                                .foregroundStyle(cacheRateColor(rate))
                        }
                        Spacer()
                        Text("输出含 \(number(row.amount.tokens.thinking)) 思考 Token")
                    }.foregroundStyle(.secondary).font(.callout)
                }.padding(16).panel(13)
                Picker("明细",selection:$grouping) {
                    ForEach(Grouping.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width:300)
                VStack(spacing:0) {
                    HStack(spacing:10) {
                        Text(grouping.rawValue).frame(maxWidth:.infinity,alignment:.leading)
                        Text("次数").frame(width:44,alignment:.trailing)
                        Text("输入").frame(width:85,alignment:.trailing)
                        Text("缓存读写").frame(width:96,alignment:.trailing)
                        Text("输出").frame(width:74,alignment:.trailing)
                        Text("费用").frame(width:112,alignment:.trailing)
                    }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,14).frame(height:33)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing:0) {
                            ForEach(sections) { section in
                                let a = Amount(section.calls,rates:prefs.rates)
                                HStack(spacing:10) {
                                    VStack(alignment:.leading,spacing:3) {
                                        Text(section.title).lineLimit(1).fontWeight(.medium)
                                        Text(section.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }.frame(maxWidth:.infinity,alignment:.leading)
                                    Text(String(a.count)).frame(width:44,alignment:.trailing)
                                    Text(number(a.tokens.input)).frame(width:85,alignment:.trailing)
                                    Text(number(a.tokens.read+a.tokens.write)).frame(width:96,alignment:.trailing)
                                        .help("读取 \(number(a.tokens.read)) · 写入 \(number(a.tokens.write))")
                                    Text(number(a.tokens.output)).frame(width:74,alignment:.trailing)
                                    Text(a.count == 0 ? "无用量记录" : prefs.money(a,precise:true)).fontWeight(.medium).frame(width:112,alignment:.trailing)
                                }.digits(12.5).padding(.horizontal,14).frame(height:49)
                                    .help((section.calls.first?.model ?? "") + (a.tokens.cacheHitRate.map { " · 缓存命中 \(QuotaUsage.percent($0))" } ?? "")).textSelection(.enabled)
                                Divider().padding(.horizontal,14).opacity(0.5)
                            }
                        }
                    }.id(grouping)
                }.frame(height:281).panel(13)
                Text("按用户消息时间划分轮次，子任务按调用时间归入对应轮次。只统计有用量记录的调用。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(24).frame(width:760).background(Color.canvas)
    }
}
