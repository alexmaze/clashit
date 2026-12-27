import ClashCore
import SwiftUI

struct KernelSettingsView: View {
    @Bindable var client: Client
    @LocalState private var portInput = ""
    @LocalState private var portError: String?
    private var kernel: KernelManager { client.kernel }
    private var locked: Bool { client.running || client.busy || kernel.working }

    private func edit(_ action: () throws -> Void) {
        do { try action() } catch { kernel.notice = error.localizedDescription }
    }

    private func applyPortInput() {
        let trimmed = portInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), (1024...65535).contains(value) else {
            portError = "端口需在 1024–65535 之间。"
            return
        }
        portError = nil
        if client.port != value { client.port = value }
    }

    var body: some View {
        Section("本机内核") {
            Picker(
                "内核来源",
                selection: Binding(
                    get: { kernel.state.source },
                    set: { value in edit { try kernel.select(value) } }
                )
            ) {
                Text("Clashit 托管").tag(KernelState.Source.managed)
                Text("外部内核").tag(KernelState.Source.external)
            }.disabled(locked || kernel.readOnly)

            if kernel.managed {
                managed
            } else {
                HStack {
                    TextField(
                        "可执行文件",
                        text: Binding(
                            get: { kernel.state.externalPath },
                            set: { file in edit { try kernel.select(.external, externalPath: file) } }))
                    Button("选择…") {
                        let panel = NSOpenPanel()
                        if panel.runModal() == .OK, let url = panel.url {
                            edit { try kernel.select(.external, externalPath: url.path) }
                        }
                    }
                    Button("重新发现") { edit { try kernel.select(.external, externalPath: Engine.defaultPath) } }
                }.disabled(locked)
                Text("外部内核由你自行维护。Clashit 不会更新或删除这个文件。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let text = kernel.notice {
                Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            TextField("混合端口", text: $portInput)
                .disabled(client.running || client.busy)
                .onSubmit { applyPortInput() }
                .onChange(of: portInput) {
                    let trimmed = portInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let value = Int(trimmed), (1024...65535).contains(value) {
                        portError = nil
                        if client.port != value { client.port = value }
                    } else if !trimmed.isEmpty {
                        portError = "端口需在 1024–65535 之间。"
                    }
                }
                .onAppear { portInput = String(client.port) }
                .onChange(of: client.port) {
                    if portInput != String(client.port) { portInput = String(client.port) }
                    portError = nil
                }
            if let portError {
                Text(portError).font(.callout).foregroundStyle(.orange)
            }
            HStack {
                Button("恢复默认端口") { client.port = 7890 }
                Button("选择空闲端口") {
                    do { client.port = try Engine.freePort() } catch { client.report(error) }
                }
            }.disabled(client.running || client.busy)
        }.confirmationDialog("切换内核会短暂中断现有连接", isPresented: $client.kernelChoice) {
            Button("立即重启并应用") { client.restartWithPendingKernel() }
            Button("下次启动时应用", role: .cancel) {}
        } message: {
            Text("将切换至 Mihomo \(kernel.state.pending?.version.description ?? "")。切换 TUN 或配置不会触发延后更新。")
        }
    }

    @ViewBuilder private var managed: some View {
        LabeledContent(client.running ? "正在运行" : "已选版本") {
            let version = client.running ? client.version : kernel.state.current.version.description
            let label = version == "0.0.0" ? "开发环境" : "Mihomo " + version
            let source =
                kernel.selected.bundled ? (kernel.selected.version.description == "0.0.0" ? "本机" : "内置") : "已下载"
            Text("\(label) · \(source) · \(KernelUpdater.arch)")
                .textSelection(.enabled)
        }
        Toggle(
            "每 24 小时检查正式版更新",
            isOn: Binding(
                get: { kernel.state.autoCheck }, set: { enabled in edit { try kernel.setAutoCheck(enabled) } }
            )
        ).disabled(kernel.readOnly || client.busy)
        if let progress = kernel.progress {
            HStack {
                Text(progress == 1 ? "正在校验" : "下载中 \(Int(progress * 100))%")
                ProgressView(value: progress)
                Button("取消") { client.kernelTask?.cancel() }
            }
        } else if let trial = kernel.state.trial {
            LabeledContent("正在试用", value: trial.to.version.description)
        } else if let pending = kernel.state.pending {
            HStack {
                Text("待应用 · \(pending.version.description)")
                Spacer()
                if client.running {
                    Button("立即重启并应用") { client.kernelChoice = true }
                }
                Button("取消切换") {
                    edit {
                        try kernel.cancelPending()
                        kernel.notice = nil
                    }
                }
            }.disabled(client.busy)
        } else {
            HStack {
                if let offered = kernel.offered {
                    Text("新版本 \(offered.description)").foregroundStyle(Ink.blue)
                    Button("一键升级") { client.downloadKernel() }.buttonStyle(.borderedProminent)
                } else if let last = kernel.state.lastCheckedAt {
                    Text("上次检查 \(last.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(kernel.checking ? "正在检查…" : "检查更新") { client.checkKernel(force: true) }
            }.disabled(kernel.working || kernel.readOnly || client.busy)
            if !kernel.alternatives.isEmpty {
                Menu("切换到保留版本") {
                    ForEach(kernel.alternatives, id: \.self) { item in
                        Button("\(item.bundled ? "内置版本" : "上一版本") · \(item.version.description)") {
                            client.chooseRollback(item)
                        }
                    }
                }.disabled(kernel.working || kernel.readOnly || client.busy)
            }
        }
    }
}
