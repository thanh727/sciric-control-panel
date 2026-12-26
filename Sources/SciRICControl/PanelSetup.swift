import SwiftUI

extension ControlPanel {
    @ViewBuilder
    func setupView(_ state: CoreSnapshot) -> some View {
        switch model.setup {
        case .machine: setupMachine(state)
        case .core: setupInstall
        case .connect: setupConnect(state)
        case .done: setupDone(state)
        }
    }

    private func setupMachine(_ state: CoreSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelHero(caption: model.language.text("setup.caption"), symbol: "shippingbox",
                      title: model.language.text("setup.install.title"),
                      subtitle: model.language.text("setup.install.summary")) {}
            PanelHeading(title: model.language.text("setup.preflight"))
            PanelSurface {
                PanelSetting(title: "Codex", detail: model.codexStatus.text, symbol: "display") {
                    if model.profile?.codexApplication == nil {
                        Button(model.language.text("codex.setup")) { model.openCodex() }
                            .buttonStyle(PanelActionStyle(kind: .link))
                    } else {
                        PanelStatusBadge(text: model.language.text("common.found"), symbol: "checkmark.circle", color: PanelPalette.positive)
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("setup.runtime"),
                             detail: state.missingRequired.isEmpty
                                ? model.language.text("setup.runtime.ready")
                                : model.language.text("setup.runtime.missing", state.missingRequired.joined(separator: ", ")),
                             symbol: "arrow.down.to.line", tone: .teal) {
                    if state.runtimeDownloadBytes > 0 {
                        Text(state.runtimeDownloadBytes.formatted(.byteCount(style: .file)))
                            .foregroundStyle(PanelPalette.secondary)
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("setup.presentation"),
                             detail: model.language.text("setup.presentation.detail"),
                             symbol: "rectangle.on.rectangle", tone: .orange) {
                    if state.missingOptional.contains(where: { $0 != "git" }) {
                        Button(model.language.text("setup.install.optional")) {
                            model.onboarding = false
                            model.section = .diagnostics
                        }.buttonStyle(PanelActionStyle(kind: .link))
                    } else {
                        PanelStatusBadge(text: model.language.text("common.found"), symbol: "checkmark.circle", color: PanelPalette.positive)
                    }
                }
                if state.missingOptional.contains("git") {
                    PanelRule()
                    PanelSetting(title: "Git", detail: model.language.text("setup.git.detail"), symbol: "terminal") {
                        Button(model.language.text("setup.git.install")) { model.installGit() }.buttonStyle(PanelActionStyle(kind: .link))
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("setup.local.data"),
                             detail: model.language.text(model.profile?.label ?? "setup.profile.unknown"),
                             symbol: "checkmark.shield", tone: .purple) {
                    PanelStatusBadge(text: model.language.text("setup.profile.owner"), symbol: "person.crop.circle")
                }
            }
            PanelHint(text: model.language.text("setup.space",
                CoreController.estimatedDiskBytes.formatted(.byteCount(style: .file).locale(model.language.locale))))
            HStack {
                Spacer()
                Button(model.language.text("common.later")) { leaveSetup() }.buttonStyle(PanelActionStyle())
                Button(model.language.text("common.continue")) { model.setup = .core }
                    .buttonStyle(PanelActionStyle(kind: .primary))
                    .accessibilityIdentifier("setup-next")
            }
        }
        .disabled(model.busy)
    }

    private var setupInstall: some View {
        VStack(alignment: .leading, spacing: 14) {
            let stage = model.installStage
            Text(model.language.text(stage == nil ? "setup.step.core" : "setup.install.running"))
                .font(.system(size: 20, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let stage {
                ProgressView(value: Double(stage.rawValue), total: Double(CoreInstallStage.allCases.count))
                    .tint(PanelPalette.control)
                    .accessibilityLabel(model.language.text("setup.install.progress"))
                    .accessibilityValue(setupStageTitle(stage))
                Text(model.operation)
                    .font(.system(size: 12))
                    .foregroundStyle(PanelPalette.secondary)
            } else {
                Text(model.language.text("setup.install.verification"))
                    .foregroundStyle(PanelPalette.secondary)
            }
            PanelSurface {
                ForEach(CoreInstallStage.allCases, id: \.self) { task in
                    if task != .verifyArchive { PanelRule() }
                    PanelSetting(title: setupStageTitle(task)) {
                        if let stage, stage.rawValue > task.rawValue {
                            PanelStatusBadge(text: model.language.text("setup.install.completed"), symbol: "checkmark.circle", color: PanelPalette.positive)
                        } else if stage == task {
                            ProgressView().controlSize(.small).accessibilityLabel(model.language.text("setup.install.active"))
                        } else {
                            Text(model.language.text("setup.install.wait")).foregroundStyle(PanelPalette.secondary)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                if stage != nil {
                    if model.canCancel {
                        Button(model.language.text("setup.install.cancel")) { model.cancelPreparation() }.buttonStyle(PanelActionStyle())
                    }
                } else {
                    Button(model.language.text("common.back")) { model.setup = .machine }.buttonStyle(PanelActionStyle())
                    Button(model.language.text("setup.step.core")) { model.install(setupFlow: true) }
                        .buttonStyle(PanelActionStyle(kind: .primary))
                        .accessibilityIdentifier("setup-install")
                }
            }
        }
    }

    private func setupConnect(_ state: CoreSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            let installed = state.groups.reduce(0) { $0 + $1.installedCount }
            PanelHero(caption: model.language.text("setup.installed.caption"), symbol: "checkmark.circle",
                      title: model.language.text("setup.step.connect"),
                      subtitle: model.language.text("setup.registered", Int64(installed))) {}
            PanelHeading(title: model.language.text("setup.automation"))
            PanelSurface {
                PanelSetting(title: "CRO-FIRST", detail: model.language.text("setup.automation.cro"),
                             symbol: PanelSection.cro.symbol) { EmptyView() }
                PanelRule()
                PanelSetting(title: "CEE-LAST", detail: model.language.text("setup.automation.cee"),
                             symbol: PanelSection.cee.symbol, tone: .teal) { EmptyView() }
                PanelRule()
                PanelSetting(title: model.language.text("setup.automation.hooks")) {
                    Text(model.hookStatus).foregroundStyle(PanelPalette.secondary)
                }
                if state.portableRuntimeAvailable || state.runtimePathLinked {
                    PanelRule()
                    VStack(alignment: .leading, spacing: 8) { runtimeLink(state) }
                        .padding(15)
                }
            }
            PanelNote(symbol: "checkmark.shield") {
                Text(model.language.text("setup.automation.detail"))
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { Spacer(); setupConnectActions }
                VStack(alignment: .trailing, spacing: 8) { setupConnectActions }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .disabled(model.busy)
    }

    @ViewBuilder
    private var setupConnectActions: some View {
        Button(model.language.text("common.later")) { model.setup = .done }.buttonStyle(PanelActionStyle())
        Button(model.language.text("setup.automation.check")) { model.probeNative() }.buttonStyle(PanelActionStyle())
        Button(model.codexOpenTitle) { model.openCodex() }.buttonStyle(PanelActionStyle())
        Button(model.language.text("common.continue")) { model.setup = .done }.buttonStyle(PanelActionStyle(kind: .primary))
    }

    private func setupDone(_ state: CoreSnapshot) -> some View {
        let installed = state.groups.reduce(0) { $0 + $1.installedCount }
        let ready = state.groups.reduce(0) { $0 + $1.readyCount }
        return VStack(alignment: .leading, spacing: 14) {
            PanelHero(caption: "Free Core · v" + (state.version ?? "—"), symbol: "checkmark.circle",
                      title: model.language.text("setup.done.title"),
                      subtitle: model.language.text("setup.done.subtitle")) {}
            PanelHeading(title: model.language.text("setup.done.results"))
            PanelSurface {
                PanelSetting(title: model.language.text("setup.done.modules", Int64(state.groups.count(where: { $0.installedCount > 0 }))),
                             detail: model.language.text("setup.done.capabilities", Int64(installed), Int64(ready)),
                             symbol: "square.stack.3d.up") {
                    PanelStatusBadge(text: model.language.text("setup.done.verified"), symbol: "checkmark.circle", color: PanelPalette.positive)
                }
                PanelRule()
                PanelSetting(title: model.language.text("setup.done.automation"), detail: model.language.text("setup.done.automation.detail"),
                             symbol: "bolt", tone: .purple) {
                    Text(model.hookStatus).foregroundStyle(PanelPalette.secondary)
                }

            }
            if !state.missingOptional.isEmpty {
                PanelHint(text: model.language.text("setup.optional", state.missingOptional.joined(separator: ", ")))
            }
            HStack {
                Spacer()
                Button(model.codexOpenTitle) { model.openCodex() }.buttonStyle(PanelActionStyle())
                Button(model.language.text("setup.done.manage")) { leaveSetup() }.buttonStyle(PanelActionStyle(kind: .primary))
            }
        }
    }

    private func leaveSetup() {
        model.onboarding = false
        model.section = .overview
    }

    private func setupStageTitle(_ stage: CoreInstallStage) -> String {
        let key = switch stage {
        case .verifyArchive: "setup.stage.verify"
        case .prepareTools: "setup.stage.tools"
        case .register: "setup.stage.register"
        case .verifyInstallation: "setup.stage.readback"
        }
        return model.language.text(key)
    }
}
