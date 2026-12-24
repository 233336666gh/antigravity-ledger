import SwiftUI

struct PartnerLine: View {
    let store: Store
    let open: () -> Void
    var body: some View {
        Button(action:open) {
            HStack(spacing:18) {
                Label("对方用量",systemImage:store.cloudRoom != nil ? "icloud.fill" : "person.2.fill")
                    .foregroundStyle(Color.inkBlue).font(.system(size:14,weight:.medium))
                if let other = store.sharing.partner {
                    amount("周限额",other.sinceResetUSD)
                    amount("5 小时",other.fiveHourUSD)
                    amount(Calendar.current.isDate(other.updatedAt,inSameDayAs:store.now) ? "今天" : stamp(other.updatedAt,"M/d"),other.todayUSD)
                    Spacer(minLength:2)
                    Text(stamp(other.updatedAt,"MM/dd HH:mm") + " 更新")
                        .font(.callout).foregroundStyle(store.now.timeIntervalSince(other.updatedAt) > 15*60 ? Color.orange : Color.secondary)
                } else {
                    Text(store.sharing.issue?.message ?? "等待对方加入共享房间并同步").font(.callout).foregroundStyle(.secondary)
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

private enum ShareTab: String, CaseIterable, Identifiable {
    case cloud = "云同步（推荐）", folder = "共享文件夹"
    var id: String { rawValue }
}

struct ShareView: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var tab = ShareTab.cloud
    @State private var roomCodeInput = ""
    @State private var copied = false
    @State private var chosen: URL?
    @State private var confirm = false
    @State private var showSwitchToCloud = false

    private var codeValid: Bool {
        CloudRoom.normalizeCode(roomCodeInput) != nil
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                SheetTitle(title:"双人共享",icon:"person.2.fill")
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if let room = store.cloudRoom {
                comparison
                HStack(spacing: 10) {
                    Image(systemName: "cloud.fill").foregroundStyle(Color.inkBlue)
                    Text("云同步房间：").foregroundStyle(.secondary)
                    Text(room.code).font(.system(size: 13, weight: .medium, design: .monospaced)).textSelection(.enabled)
                    Button(copied ? "已复制" : "复制房间码") {
                        copyToPasteboard(room.code)
                    }.controlSize(.small)
                    Spacer()
                    Button("立即同步") { Task { await store.refresh() } }.disabled(store.updatingShare || store.loading)
                }
                if let sent = store.sharing.written {
                    Text("本机摘要上传于 " + stamp(sent,"M 月 d 日 HH:mm:ss") + "，无需 iCloud 文件夹，自动跟随当前代理设置。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else if let folder = store.folder {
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
                Divider()
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").foregroundStyle(Color.inkBlue)
                    Text("觉得 iCloud 麻烦？可改用房间码云同步，秒开即用。").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("改用云同步（免 iCloud）") { showSwitchToCloud = true }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
            } else {
                Picker("共享方式", selection: $tab) {
                    ForEach(ShareTab.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if tab == .cloud {
                    cloudSetup
                } else {
                    folderSetup
                }
            }

            if let issue = store.sharing.issue ?? (store.isSharingActive ? nil : store.defaultShareIssue) {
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
                        Text("可在「系统设置 → 隐私与安全性 → 文件与文件夹」中确认已允许「Antigravity 账本」访问 iCloud 云盘，或改用上方「云同步（推荐）」。")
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
                Text("周限额、5 小时、当日费用以美元同步，按各自汇率显示。不含对话、标题或账号。")
                Text("运行时每 30 秒自动同步。退出后保留对方最后一次收到的摘要。")
            }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                if store.updatingShare { ProgressView().controlSize(.small) }
                if store.cloudRoom != nil {
                    Button("退出房间…",role:.destructive) { confirm = true }.disabled(store.updatingShare)
                    Spacer()
                    Text("请勿泄露房间码").font(.footnote).foregroundStyle(.secondary)
                } else if store.folder != nil {
                    Button("停止共享…",role:.destructive) { confirm = true }.disabled(store.updatingShare)
                    Spacer()
                    Text("只分享给信任的人").font(.footnote).foregroundStyle(.secondary)
                } else if tab == .folder {
                    Text("请选双方专用文件夹，勿选整个云盘。").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    Button("开启共享") {
                        if let chosen {
                            Task { await store.refresh(); await store.publish(to:ShareFolder(url:chosen),force:true) }
                        }
                    }.buttonStyle(.borderedProminent).disabled(chosen == nil || store.updatingShare || store.loading)
                } else {
                    Text("自动跟随更新面板中的代理设置").font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .padding(24)
        .frame(width:580)
        .background(Color.canvas)
        .alert(store.cloudRoom != nil ? "退出当前云同步房间？" : "停止共享并移除本机摘要？", isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button(store.cloudRoom != nil ? "退出房间" : "停止并移除", role:.destructive) {
                chosen = nil
                Task { await store.disconnect() }
            }
        } message: {
            Text(store.cloudRoom != nil ? "会从云同步房间移除你的摘要，本地对话记录不受影响。之后可随时用相同房间码重新加入。" : "只移除本机在此文件夹写入的摘要。对方的文件和本地对话会保留。")
        }
        .sheet(isPresented: $showSwitchToCloud) {
            VStack(alignment: .leading, spacing: 16) {
                SheetTitle(title: "改用云同步", icon: "cloud.fill")
                cloudSetup
                HStack {
                    Spacer()
                    Button("取消") { showSwitchToCloud = false }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(24)
            .frame(width: 520)
            .background(Color.canvas)
        }
    }

    private var cloudSetup: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("1. 创建新房间").font(.headline)
                Text("自动生成随机房间码并复制，发给朋友即可加入，无需 iCloud 或 Apple 账号。")
                    .font(.callout).foregroundStyle(.secondary)
                Button("创建新房间并开启同步") {
                    let code = CloudRoom.generateCode()
                    Task {
                        if store.checked == nil { await store.refresh() }
                        let ok = await store.connectCloud(code: code)
                        if ok {
                            copyToPasteboard(code)
                            showSwitchToCloud = false
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.updatingShare)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("2. 或加入对方的房间").font(.headline)
                HStack(spacing: 10) {
                    TextField("输入房间码（如 ag-xxxx-xxxx-xxxx-xxxx）", text: $roomCodeInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 13, design: .monospaced))
                    Button("加入房间") {
                        let code = roomCodeInput
                        Task {
                            if store.checked == nil { await store.refresh() }
                            let ok = await store.connectCloud(code: code)
                            if ok {
                                roomCodeInput = ""
                                showSwitchToCloud = false
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!codeValid || store.updatingShare)
                }
                Text("通过自建 Vercel 同步接口（香港节点）中转，只存美元金额与更新时间。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(13)
    }

    private var folderSetup: some View {
        VStack(alignment: .leading, spacing: 14) {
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
    }

    private var comparison: some View {
        VStack(alignment:.leading,spacing:14) {
            let report = store.report
            let other = store.sharing.partner
            let weeklyQuota = store.snapshot.error == nil ? store.quotaUsage(for: .week, report: report) : nil
            let fiveQuota = store.snapshot.error == nil ? store.quotaUsage(for: .five, report: report) : nil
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
            if weeklyQuota != nil || fiveQuota != nil {
                Divider()
                VStack(alignment:.leading,spacing:8) {
                    Text("官方额度与个人占比估算").font(.subheadline.weight(.medium))
                    if let weeklyQuota {
                        HStack {
                            Text("周额度").foregroundStyle(.secondary)
                            Spacer()
                            Text(weeklyQuota.summary).digits(13,weight:.medium)
                                .help(weeklyQuota.detail(prefs: store.prefs))
                        }
                    }
                    if let fiveQuota {
                        HStack {
                            Text("5 小时额度").foregroundStyle(.secondary)
                            Spacer()
                            Text(fiveQuota.summary).digits(13,weight:.medium)
                                .help(fiveQuota.detail(prefs: store.prefs))
                        }
                    }
                    Text("括号内按「我 / (我 + 对方)」金额占比估算个人已用额度。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Divider()
            Text(other == nil ? "尚未收到对方的摘要，请确认双方已加入同一个房间或文件夹。" : "按各自电脑的日期和重置设置计算。未取得周期或单价时显示“—”。")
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

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            copied = false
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
