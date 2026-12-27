import ClashCore
import ClashL10n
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
            portError = L10n.t("kernel.settings.portError")
            return
        }
        portError = nil
        if client.port != value { client.port = value }
    }

    var body: some View {
        Section(L10n.t("kernel.settings.section")) {
            Picker(
                L10n.t("kernel.settings.source"),
                selection: Binding(
                    get: { kernel.state.source },
                    set: { value in edit { try kernel.select(value) } }
                )
            ) {
                Text(L10n.t("kernel.settings.managed")).tag(KernelState.Source.managed)
                Text(L10n.t("kernel.settings.external")).tag(KernelState.Source.external)
            }.disabled(locked || kernel.readOnly)

            if kernel.managed {
                managed
            } else {
                HStack {
                    TextField(
                        L10n.t("kernel.settings.executable"),
                        text: Binding(
                            get: { kernel.state.externalPath },
                            set: { file in edit { try kernel.select(.external, externalPath: file) } }))
                    Button(L10n.t("kernel.settings.choose")) {
                        let panel = NSOpenPanel()
                        if panel.runModal() == .OK, let url = panel.url {
                            edit { try kernel.select(.external, externalPath: url.path) }
                        }
                    }
                    Button(L10n.t("kernel.settings.rediscover")) {
                        edit { try kernel.select(.external, externalPath: Engine.defaultPath) }
                    }
                }.disabled(locked)
                Text(L10n.t("kernel.settings.externalNote"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let text = kernel.notice {
                Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            TextField(L10n.t("kernel.settings.mixedPort"), text: $portInput)
                .disabled(client.running || client.busy)
                .onSubmit { applyPortInput() }
                .onChange(of: portInput) {
                    let trimmed = portInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let value = Int(trimmed), (1024...65535).contains(value) {
                        portError = nil
                        if client.port != value { client.port = value }
                    } else if !trimmed.isEmpty {
                        portError = L10n.t("kernel.settings.portError")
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
                Button(L10n.t("kernel.settings.defaultPort")) { client.port = 7890 }
                Button(L10n.t("kernel.settings.freePort")) {
                    do { client.port = try Engine.freePort() } catch { client.report(error) }
                }
            }.disabled(client.running || client.busy)
        }.confirmationDialog(L10n.t("kernel.confirm.title"), isPresented: $client.kernelChoice) {
            Button(L10n.t("kernel.settings.restartAndApply")) { client.restartWithPendingKernel() }
            Button(L10n.t("kernel.confirm.nextStart"), role: .cancel) {}
        } message: {
            Text(L10n.t("kernel.confirm.message", kernel.state.pending?.version.description ?? ""))
        }
    }

    @ViewBuilder private var managed: some View {
        LabeledContent(client.running ? L10n.t("kernel.settings.running") : L10n.t("kernel.settings.selected")) {
            let version = client.running ? client.version : kernel.state.current.version.description
            let label = version == "0.0.0" ? L10n.t("kernel.settings.devEnv") : "Mihomo " + version
            let source =
                kernel.selected.bundled
                ? (kernel.selected.version.description == "0.0.0"
                    ? L10n.t("kernel.settings.sourceLocal")
                    : L10n.t("kernel.settings.sourceBundled"))
                : L10n.t("kernel.settings.sourceDownloaded")
            Text("\(label) · \(source) · \(KernelUpdater.arch)")
                .textSelection(.enabled)
        }
        Toggle(
            L10n.t("kernel.settings.autoCheck"),
            isOn: Binding(
                get: { kernel.state.autoCheck }, set: { enabled in edit { try kernel.setAutoCheck(enabled) } }
            )
        ).disabled(kernel.readOnly || client.busy)
        if let progress = kernel.progress {
            HStack {
                Text(
                    progress == 1
                        ? L10n.t("kernel.settings.verifying")
                        : L10n.t("kernel.settings.downloading", Int(progress * 100)))
                ProgressView(value: progress)
                Button(L10n.t("common.cancel")) { client.kernelTask?.cancel() }
            }
        } else if let trial = kernel.state.trial {
            LabeledContent(L10n.t("kernel.settings.testing"), value: trial.to.version.description)
        } else if let pending = kernel.state.pending {
            HStack {
                Text(L10n.t("kernel.settings.pending", pending.version.description))
                Spacer()
                if client.running {
                    Button(L10n.t("kernel.settings.restartAndApply")) { client.kernelChoice = true }
                }
                Button(L10n.t("kernel.settings.cancelSwitch")) {
                    edit {
                        try kernel.cancelPending()
                        kernel.notice = nil
                    }
                }
            }.disabled(client.busy)
        } else {
            HStack {
                if let offered = kernel.offered {
                    Text(L10n.t("kernel.settings.newVersion", offered.description)).foregroundStyle(Ink.blue)
                    Button(L10n.t("kernel.settings.upgradeNow")) { client.downloadKernel() }
                        .buttonStyle(.borderedProminent)
                } else if let last = kernel.state.lastCheckedAt {
                    Text(
                        L10n.t(
                            "kernel.settings.lastChecked",
                            L10n.date(last, date: .abbreviated, time: .shortened))
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(kernel.checking ? L10n.t("kernel.settings.checking") : L10n.t("kernel.settings.checkNow")) {
                    client.checkKernel(force: true)
                }
            }.disabled(kernel.working || kernel.readOnly || client.busy)
            if !kernel.alternatives.isEmpty {
                Menu(L10n.t("kernel.settings.rollbackMenu")) {
                    ForEach(kernel.alternatives, id: \.self) { item in
                        Button(
                            "\(item.bundled ? L10n.t("kernel.settings.bundledVersion") : L10n.t("kernel.settings.previousVersion")) · \(item.version.description)"
                        ) {
                            client.chooseRollback(item)
                        }
                    }
                }.disabled(kernel.working || kernel.readOnly || client.busy)
            }
        }
    }
}
