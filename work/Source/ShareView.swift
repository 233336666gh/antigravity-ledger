import SwiftUI

struct PartnerLine: View {
    let store: Store
    let open: () -> Void
    var body: some View {
        Button(action:open) {
            HStack(spacing:18) {
                Label("对方用量",systemImage:"person.2.fill")
                    .foregroundStyle(Color.inkBlue).font(.system(size:14,weight:.medium))
                if let other = store.sharing.partner {
                    amount("周限额",other.sinceResetUSD)
                    amount("5 小时",other.fiveHourUSD)
                    amount(Calendar.current.isDate(other.updatedAt,inSameDayAs:store.now) ? "今天" : stamp(other.updatedAt,"M/d"),other.todayUSD)
                    Spacer(minLength:2)
                    Text(stamp(other.updatedAt,"MM/dd HH:mm") + " 更新")
                        .font(.callout).foregroundStyle(store.now.timeIntervalSince(other.updatedAt) > 15*60 ? Color.orange : Color.secondary)
                } else {
                    Text(store.sharing.issue?.message ?? "等待对方开启共享并完成云盘同步").font(.callout).foregroundStyle(.secondary)
                    Spacer(minLength:2)
                }
                Image(systemName:store.sharing.issue == nil ? "chevron.right" : "exclamationmark.circle")
                    .foregroundStyle(store.sharing.issue == nil ? Color.secondary : .orange)
            }.lineLimit(1).minimumScaleFactor(0.78).padding(.horizontal,20).frame(height:52).panel(14)
        }.buttonStyle(.plain)
    }
    private func amount(_ title: String, _ value: Double?) -> some View {
        HStack(spacing:6) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value.map { store.prefs.money($0) } ?? "—").digits(15,weight:.semibold)
        }
    }
}

struct ShareView: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: URL?
    @State private var confirm = false
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                SheetTitle(title:"双人共享",icon:"person.2.fill")
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let folder = store.folder {
                comparison
                HStack {
                    Image(systemName:"folder.fill").foregroundStyle(Color.inkBlue)
                    Text(folder.url.lastPathComponent).lineLimit(1).help(folder.url.path)
                    Spacer()
                    Button("更换文件夹…") {
                        if let picked = pickFolder() {
                            Task { await store.refresh(); await store.switchShareFolder(to: picked) }
                        }
                    }.disabled(store.updatingShare || store.loading)
                    Button("在访达中打开") { NSWorkspace.shared.open(folder.url) }
                    Button("立即更新") { Task { await store.refresh() } }.disabled(store.updatingShare || store.loading)
                }
                if folder.url.standardizedFileURL != ShareFolder.defaultURL.standardizedFileURL,
                   store.sharing.issue == .notShared {
                    Button("切换到默认目录「\(ShareFolder.defaultFolderName)」") {
                        Task { await store.refresh(); await store.switchShareFolder(to: ShareFolder.defaultURL) }
                    }
                    .controlSize(.small)
                    .disabled(store.updatingShare || store.loading)
                }
                if let sent = store.sharing.written {
                    Text("本机摘要写入于 " + stamp(sent,"M 月 d 日 HH:mm:ss") + "，云盘同步可能稍有延迟。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("两台 Mac 选择同一个共享文件夹，即可在首页查看对方的最新金额。").fixedSize(horizontal:false,vertical:true)
                VStack(alignment:.leading,spacing:15) {
                    step(1,"在 iCloud 云盘新建空文件夹","由一人通过访达共享，选择“协作”“仅受邀用户”和“可编辑”。")
                    step(2,"另一人接受邀请","在访达中打开共享文件夹，确认可以编辑。")
                    step(3,"双方在账本里选择这个文件夹","分别点“开启共享”。无需共用 Apple 或 Google 账号。")
                }.padding(17).frame(maxWidth:.infinity,alignment:.leading).panel(13)
                if store.repairedUnsharedDefaultFolder {
                    Text("已自动将未共享的本地「antigravity 统计」文件夹移入废纸篓。请点下方「一键加入 iCloud 共享」，在 Safari 中用受邀 Apple ID 接受共享即可自动连接。")
                        .font(.callout).foregroundStyle(Color.inkBlue).fixedSize(horizontal:false,vertical:true)
                }
                if ShareFolder.defaultInviteURL != nil {
                    HStack(spacing: 10) {
                        Button("一键加入 iCloud 共享") {
                            store.openDefaultShareInvite()
                        }
                        .buttonStyle(.borderedProminent)
                        if store.waitingForDefaultShare {
                            ProgressView().controlSize(.small)
                        }
                        Spacer()
                    }
                    if store.waitingForDefaultShare {
                        Text("已打开 iCloud 共享链接：在浏览器/访达中接受共享并等待同步后，本应用会自动连接，无需再手动选择文件夹。")
                            .font(.callout).foregroundStyle(Color.inkBlue).fixedSize(horizontal:false,vertical:true)
                    }
                }
                HStack {
                    Button("尝试访问默认目录") {
                        Task { await store.refresh(); await store.connectDefaultShare(manual: true) }
                    }.disabled(store.updatingShare || store.loading)
                    Button("选择共享文件夹…") { choose() }.disabled(store.updatingShare)
                    if let chosen {
                        Text(chosen.lastPathComponent).lineLimit(1).truncationMode(.middle).help(chosen.path)
                    } else { Text("默认：iCloud 云盘 / \(ShareFolder.defaultFolderName)").font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    Spacer()
                    if let url = URL(string:"https://support.apple.com/zh-cn/guide/mac-help/mchl91854a7a/mac") { Link("共享指南 ↗",destination:url) }
                }
            }
            if let issue = store.sharing.issue ?? store.defaultShareIssue {
                VStack(alignment:.leading,spacing:6) {
                    Label(issue.message,systemImage:issue == .permission ? "lock.trianglebadge.exclamationmark" : "exclamationmark.circle")
                        .foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                    if issue == .notShared {
                        HStack(spacing: 10) {
                            Button("在访达中显示冲突文件夹") {
                                NSWorkspace.shared.activateFileViewerSelecting([ShareFolder.defaultURL])
                            }.controlSize(.small)
                            if ShareFolder.defaultInviteURL != nil {
                                Button("一键加入 iCloud 共享") {
                                    store.openDefaultShareInvite()
                                }.buttonStyle(.borderedProminent).controlSize(.small)
                            }
                        }
                    }
                    if issue == .permission || issue == .notFound {
                        Text("可在「系统设置 → 隐私与安全性 → 文件与文件夹」中确认已允许「Antigravity 账本」访问 iCloud 云盘，或点击「选择共享文件夹…」手动授权。")
                            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        Button("打开系统隐私与安全性设置") {
                            if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                                NSWorkspace.shared.open(url)
                            }
                        }.controlSize(.small)
                    }
                }
            }
            if let file = store.leftover {
                Text(file.path).textSelection(.enabled).font(.footnote).lineLimit(3)
            }
            VStack(alignment:.leading,spacing:7) {
                Label("仅共享三项金额和更新时间",systemImage:"lock.fill").font(.headline)
                Text("今天、重置以来、累计费用以美元写入，按各自的汇率显示。不含对话、标题或账号。文件夹内有权限的人都可查看摘要。")
                Text("运行时每 30 秒检查一次，金额变化时更新，空闲时每 5 分钟更新。退出后保留最后的摘要。")
            }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                if store.updatingShare { ProgressView().controlSize(.small) }
                if store.folder != nil {
                    Button("停止共享…",role:.destructive) { confirm = true }.disabled(store.updatingShare)
                    Spacer()
                    Text("只分享给信任的人").font(.footnote).foregroundStyle(.secondary)
                } else {
                    Text("请选双方专用文件夹，勿选整个云盘。").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("开启共享") {
                        if let chosen {
                            Task { await store.refresh(); await store.publish(to:ShareFolder(url:chosen),force:true) }
                        }
                    }.buttonStyle(.borderedProminent).disabled(chosen == nil || store.updatingShare || store.loading)
                }
            }
        }.padding(24).frame(width:564).background(Color.canvas)
        .alert("停止共享并移除本机摘要？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("停止并移除",role:.destructive) { chosen = nil; Task { await store.disconnect() } }
        } message: {
            Text("只移除本机在此文件夹写入的摘要。对方的文件和本地对话会保留。对方已保存的副本无法撤回。")
        }
    }
    private var comparison: some View {
        VStack(alignment:.leading,spacing:14) {
            let report = store.report
            let other = store.sharing.partner
            Grid(alignment:.trailing,horizontalSpacing:20,verticalSpacing:13) {
                GridRow {
                    Text("用量").gridColumnAlignment(.leading)
                    Text("我").frame(width:160,alignment:.trailing)
                    Text("对方").frame(width:160,alignment:.trailing)
                }.font(.headline)
                Divider()
                line("周限额",report.weekly,other?.sinceResetUSD)
                line("5 小时",report.fiveHour,other?.fiveHourUSD)
                line("当日",report.today,other?.todayUSD)
                GridRow {
                    Text("更新于")
                    Text(store.checked.map { stamp($0,"MM/dd HH:mm:ss") } ?? "—")
                    Text(other.map { stamp($0.updatedAt,"MM/dd HH:mm:ss") } ?? "—")
                }.font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Text(other == nil ? "尚未收到对方的摘要，请确认双方都已开启共享。" : "按各自电脑的日期和重置设置计算。未取得周期或单价时显示“—”。")
                .foregroundStyle(.secondary).font(.callout)
            if let other, store.now.timeIntervalSince(other.updatedAt) > 900 {
                Text("对方已超过 15 分钟未更新，金额以对方上次更新当日为准。").foregroundStyle(.orange)
            }
        }.padding(17).frame(maxWidth:.infinity).panel(13)
    }
    private func line(_ name: String,_ mine: Amount?,_ other: Double?) -> some View {
        GridRow {
            Text(name)
            Text(store.snapshot.error == nil ? (mine.map { store.prefs.money($0) } ?? "—") : "—").digits(15,weight:.medium)
            Text(other.map { store.prefs.money($0) } ?? "—").digits(15,weight:.medium).foregroundStyle(Color.inkBlue)
        }
    }
    private func step(_ n: Int, _ title: String, _ note: String) -> some View {
        HStack(alignment:.top,spacing:11) {
            Text(String(n)).digits(13,weight:.bold).foregroundStyle(Color.inkBlue).frame(width:24,height:24)
                .background(Color.brand.opacity(0.1),in:Circle())
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.headline)
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    private func pickFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择双方可编辑的专用文件夹"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择文件夹"
        if FileManager.default.fileExists(atPath: ShareFolder.iCloudDriveURL.path) {
            panel.directoryURL = ShareFolder.iCloudDriveURL
        }
        return panel.runModal() == .OK ? panel.url : nil
    }
    private func choose() {
        if let url = pickFolder() { chosen = url }
    }
}
