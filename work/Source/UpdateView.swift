import SwiftUI

struct UpdateView: View {
    let store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var proxyMode: ProxyMode
    @State private var portText: String
    @State private var autoCheck: Bool

    init(store: Store) {
        self.store = store
        _proxyMode = State(initialValue: store.prefs.proxyMode)
        _portText = State(initialValue: store.prefs.proxyPort.map(String.init) ?? "")
        _autoCheck = State(initialValue: store.prefs.autoCheckUpdates)
    }

    private var parsedPort: Int? {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Int(trimmed), (1...65535).contains(value) else { return nil }
        return value
    }

    private var portInvalid: Bool {
        proxyMode == .manual && parsedPort == nil
    }

    private var busy: Bool {
        switch store.updateState {
        case .checking, .downloading, .preparing, .restarting: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                SheetTitle(title: "检查更新", icon: "arrow.down.circle.fill")
                Spacer()
                Text("v\(Updater.currentVersion) (\(Updater.currentBuild))")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }

            statusPanel

            Toggle("启动时和运行期间自动检测更新（每 6 小时静默检查一次）", isOn: $autoCheck)
                .font(.callout)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("网络代理", systemImage: "network").font(.headline)
                    Spacer()
                    Picker("代理方式", selection: $proxyMode) {
                        ForEach(ProxyMode.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 248)
                }

                if proxyMode == .manual {
                    HStack(spacing: 8) {
                        Text("本地代理地址")
                        Spacer()
                        Text("127.0.0.1 :").foregroundStyle(.secondary).monospacedDigit()
                        TextField("7890", text: $portText)
                            .multilineTextAlignment(.trailing)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 88)
                            .monospacedDigit()
                    }
                    if portInvalid {
                        Text("请输入 1 到 65535 之间的有效端口号（例如 7890）。")
                            .font(.footnote).foregroundStyle(.orange)
                    } else {
                        Text("检查和下载更新时将通过 HTTP/HTTPS 代理 127.0.0.1:\(parsedPort ?? 0)。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text("默认跟随 macOS 系统网络代理设置，修改系统代理后无需重启应用。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(17)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panel(13)

            HStack {
                Link("GitHub 仓库 ↗", destination: Updater.repoURL)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(busy ? "处理中…" : "检查更新") {
                    applyProxy()
                    Task { await store.checkForUpdate() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || portInvalid)
            }
        }
        .padding(24)
        .frame(width: 540)
        .background(Color.canvas)
        .onChange(of: proxyMode) { _, _ in applyProxyIfValid() }
        .onChange(of: portText) { _, _ in applyProxyIfValid() }
        .onChange(of: autoCheck) { _, newValue in
            var prefs = store.prefs
            prefs.autoCheckUpdates = newValue
            store.prefs = prefs
        }
    }

    @ViewBuilder
    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch store.updateState {
            case .idle:
                Text("点击“检查更新”，从 GitHub 检查并下载 Antigravity 账本最新版。")
                    .foregroundStyle(.secondary)
            case .checking:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在连接 GitHub 检查最新版本…")
                }
            case .upToDate(let current, let checkedAt):
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.mintInk).font(.title3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("当前已是最新版本（v\(current)）").font(.headline)
                        Text("检查于 " + stamp(checkedAt, "HH:mm:ss")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            case .available(let info):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("发现新版本 v\(info.version)", systemImage: "sparkles")
                            .font(.headline).foregroundStyle(Color.inkBlue)
                        Spacer()
                        if let size = info.assetSize {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if !info.notes.isEmpty {
                        Text(info.notes)
                            .font(.callout).foregroundStyle(.secondary)
                            .lineLimit(5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button(info.isReleaseAsset ? "一键下载更新" : "下载源码包（\(info.assetName)）") {
                            applyProxy()
                            Task { await store.downloadUpdate(info) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(portInvalid)
                        Spacer()
                        Link("查看说明 ↗", destination: info.pageURL).font(.callout)
                    }
                }
            case .downloading(let info, let progress):
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("正在下载 \(info.assetName)…").font(.headline)
                        Spacer()
                        if let progress {
                            Text(progress.formatted(.percent.precision(.fractionLength(0))))
                                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        }
                        Button("取消") { store.cancelUpdateDownload() }.controlSize(.small)
                    }
                    if let progress {
                        ProgressView(value: progress)
                    } else {
                        ProgressView()
                    }
                }
            case .preparing(let info):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在解压并校验 v\(info.version) 安装包…")
                        .font(.headline)
                }
            case .restarting(let info):
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在退出旧版并重启 v\(info.version)…")
                        .font(.headline)
                }
            case .readyToRestart(let info, _, _):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.mintInk).font(.title3)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("v\(info.version) 已下载并校验完成").font(.headline)
                            Text("点击下方按钮将自动替换当前应用并重启，原有设置、账号归属和共享配置都会保留。")
                                .font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack {
                        Button("立即重启并更新") {
                            store.restartAndApplyUpdate()
                        }
                        .buttonStyle(.borderedProminent)
                        Button("稍后") { dismiss() }
                        Spacer()
                        Link("查看说明 ↗", destination: info.pageURL).font(.callout)
                    }
                }
            case .downloaded(let info, let fileURL):
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.mintInk).font(.title3)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("v\(info.version) 已下载到“下载”文件夹").font(.headline)
                            Text(fileURL.lastPathComponent).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Text(info.isReleaseAsset ? "解压后将「Antigravity 账本.app」拖入「应用程序」文件夹替换旧版。" : "当前下载的是源码包，解压后按 README 编译打包。")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                        }
                        .buttonStyle(.borderedProminent)
                        Link("查看 GitHub ↗", destination: info.pageURL).font(.callout)
                    }
                }
            case .failed(let error):
                VStack(alignment: .leading, spacing: 6) {
                    Label(error.message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("提示：如果直连 GitHub 较慢或超时，可在下方切换为“手动设置端口”并填写本地代理端口。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(17)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panel(13)
    }

    private func applyProxyIfValid() {
        guard !portInvalid else { return }
        applyProxy()
    }

    private func applyProxy() {
        var prefs = store.prefs
        prefs.proxyMode = proxyMode
        if proxyMode == .manual {
            prefs.proxyPort = parsedPort
        } else if let p = parsedPort {
            prefs.proxyPort = p
        }
        store.prefs = prefs
    }
}
