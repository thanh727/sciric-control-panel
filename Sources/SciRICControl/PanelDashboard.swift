import SwiftUI

extension ControlPanel {
    @ViewBuilder
    func overview(_ state: CoreSnapshot) -> some View {
        if state.phase == .installed {
            let ready = state.groups.reduce(0) { $0 + $1.readyCount }
            let available = state.groups.reduce(0) { $0 + $1.installedCount }
            let enabled = state.groups.reduce(0) { $0 + $1.enabledCount }
            let total = state.groups.reduce(0) { $0 + $1.capabilityCount }
            let off = state.groups.reduce(0) { $0 + $1.disabledCount }
            let needsAttention = state.groups.reduce(0) { $0 + $1.needsAttentionCount }
            PanelHero(caption: "Free Core · v" + (state.version ?? "—"), symbol: "square.3.layers.3d",
                      title: ready == total && !state.needsAttention ? model.language.text("overview.ready") : model.language.text("overview.local"),
                      subtitle: model.language.text("overview.subtotal", Int64(enabled), Int64(total),
                                                    Int64(state.groups.count(where: \.isEnabled)), Int64(state.groups.count))) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { overviewActions }
                    VStack(alignment: .leading, spacing: 5) { overviewActions }
                }
                .padding(.top, 9)
            }
            Text(model.language.text("overview.inventory", Int64(available), Int64(ready), Int64(off), Int64(needsAttention)))
                .font(.system(size: 12))
                .foregroundStyle(PanelPalette.secondary)
                .monospacedDigit()

            if model.backends.contains(where: { ($0.reviewHooks ?? 0) > 0 }) {
                PanelNote(symbol: "checkmark.shield") {
                    ViewThatFits(in: .horizontal) {
                        HStack { pendingHookMessage }
                        VStack(alignment: .leading) { pendingHookMessage }
                    }
                }
            }
            let collectorAlerts = state.externalCollectors.filter(\.needsAttention)
            if !collectorAlerts.isEmpty {
                PanelNote(symbol: "exclamationmark.triangle") {
                    Text(collectorAlerts.map {
                        model.language.text("diagnostics.collector", $0.collector.rawValue.uppercased())
                    }.joined(separator: ", ") + model.language.text("overview.collector.suffix"))
                    Button(model.language.text("overview.diagnostics")) { model.section = .diagnostics }
                        .buttonStyle(PanelActionStyle(kind: .link))
                }
            }
            if !state.missingRequired.isEmpty || !state.missingOptional.isEmpty {
                let presentationTools = state.missingOptional.filter { $0 != "git" }
                PanelNote(symbol: "exclamationmark.triangle") {
                    ViewThatFits(in: .horizontal) {
                        HStack { toolsNotice(state, presentationTools: presentationTools) }
                        VStack(alignment: .leading) { toolsNotice(state, presentationTools: presentationTools) }
                    }
                }
            }
            PanelHeading(title: model.language.text("setup.done.automation")).padding(.top, 3)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { automationCards(state) }
                VStack(spacing: 9) { automationCards(state) }
            }
            HStack {
                PanelHeading(title: model.language.text("overview.modules"))
                Spacer()
                Button {
                    focusedModule = nil
                    model.section = .modules
                } label: {
                    Label(model.language.text("overview.all"), systemImage: "chevron.right")
                        .labelStyle(PanelTrailingIcon())
                }
                .buttonStyle(PanelActionStyle(kind: .link))
            }
            .padding(.top, 3)
            moduleList(state.groups.filter { $0.id != "cro" && $0.id != "cee" }, state: state)
        } else {
            PanelHero(caption: "Free Core · v\(CoreController.coreVersion)", symbol: "shippingbox",
                      title: state.phase == .missing ? model.language.text("setup.install.title") : model.language.text("overview.repair"),
                      subtitle: state.phase == .missing
                        ? model.language.text("setup.install.summary")
                        : model.language.text("overview.repair.hint")) {
                Button(state.phase == .missing ? model.language.text("overview.install") : model.language.text("overview.continue")) { model.resumeSetup() }
                    .buttonStyle(PanelActionStyle(kind: .banner))
                    .padding(.top, 9)
                    .disabled(model.busy)
                    .accessibilityIdentifier("setup-start")
            }
        }
    }

    @ViewBuilder
    private var overviewActions: some View {
        Button { model.section = .diagnostics } label: {
            Label(model.language.text("overview.check"), systemImage: "stethoscope")
        }
        .buttonStyle(PanelActionStyle(kind: .banner))
        Button {
            model.openCodex()
        } label: {
            Label(model.codexOpenTitle, systemImage: "arrow.up.right.square")
        }
        .buttonStyle(PanelActionStyle(kind: .banner))
    }

    @ViewBuilder
    private var pendingHookMessage: some View {
        Text(model.language.text("automation.waiting"))
        Button(model.language.text("overview.hooks")) { model.section = .diagnostics }.buttonStyle(PanelActionStyle(kind: .link))
    }

    @ViewBuilder
    private func toolsNotice(_ state: CoreSnapshot, presentationTools: [String]) -> some View {
        Text(state.missingRequired.isEmpty && !presentationTools.isEmpty
             ? model.language.text("overview.aps.tools")
             : model.language.text("overview.tools.missing") + (state.missingRequired + state.missingOptional).joined(separator: ", "))
        Button(model.language.text("setup.install.optional")) { model.section = .diagnostics }.buttonStyle(PanelActionStyle(kind: .link))
    }

    @ViewBuilder
    private func automationCards(_ state: CoreSnapshot) -> some View {
        ForEach(state.groups.filter { $0.id == "cro" || $0.id == "cee" }) { group in
            let design = ModuleDesign(group.id, language: model.language)
            let destination: PanelSection = group.id == "cro" ? .cro : .cee
            PanelSurface {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        PanelIcon(symbol: design.symbol, tone: design.tone)
                        moduleTitle(design, fallback: group.title)
                        Spacer(minLength: 0)
                        moduleToggle(group, state: state)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            automationStatus(group).fixedSize()
                            Spacer(minLength: 4)
                            configurationLink(destination)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            automationStatus(group)
                            configurationLink(destination)
                        }
                    }
                }
                .padding(.vertical, 13)
                .padding(.horizontal, 15)
            }
            .frame(minWidth: 250)
        }
    }

    private func automationStatus(_ group: CoreGroupState) -> some View {
        if !group.isEnabled {
            return PanelStatusBadge(text: model.language.text("common.off"), symbol: "pause.circle")
        }
        if model.backends.contains(where: { ($0.reviewHooks ?? 0) > 0 }) {
            return PanelStatusBadge(text: model.language.text("overview.codex.pending"), symbol: "clock", color: PanelPalette.warning)
        }
        if group.id == "cro", let policy = model.croPolicy {
            return PanelStatusBadge(text: "Sol · \(policy.mode.label(in: model.language))", symbol: "gauge.with.dots.needle.50percent",
                                    color: PanelPalette.positive)
        }
        if group.id == "cee", !model.targets.isEmpty {
            return PanelStatusBadge(text: model.language.text("overview.cee.registered"), symbol: "checkmark.circle", color: PanelPalette.positive)
        }
        return PanelStatusBadge(text: model.language.text("overview.routing.on"), symbol: "checkmark.circle", color: PanelPalette.positive)
    }

    private func configurationLink(_ section: PanelSection) -> some View {
        Button {
            model.section = section
        } label: {
            Label(model.language.text("common.configure"), systemImage: "chevron.right").labelStyle(PanelTrailingIcon())
        }
        .buttonStyle(PanelActionStyle(kind: .link))
    }

    func modules(_ state: CoreSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.language.text("modules.intro"))
                .foregroundStyle(PanelPalette.secondary)
            HStack {
                PanelHeading(title: "Free Core")
                Spacer()
                Text(model.language.text("modules.enabledCount", Int64(state.groups.reduce(0) { $0 + $1.enabledCount })))
                    .font(.system(size: 12)).foregroundStyle(PanelPalette.secondary)
            }
            .padding(.top, 6)
            moduleList(state.groups, state: state)
            PanelHint(text: model.language.text("modules.intro.scope"))
        }
    }

    private func moduleList(_ groups: [CoreGroupState], state: CoreSnapshot) -> some View {
        PanelSurface {
            ForEach(groups) { group in
                if group.id != groups.first?.id { PanelRule() }
                let design = ModuleDesign(group.id, language: model.language)
                HStack(spacing: 12) {
                    Button {
                        focusedModule = group.id
                        model.section = .modules
                    } label: {
                        HStack(spacing: 12) {
                            PanelIcon(symbol: design.symbol, tone: design.tone)
                            moduleTitle(design, fallback: group.title)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(model.language.text("modules.detail.help"))
                    .accessibilityIdentifier("module-\(group.id)")
                    Text(model.language.text(group.capabilityCount == 1 ? "modules.capability.one" : "modules.capability.other",
                                             Int64(group.capabilityCount)))
                        .font(.system(size: 12))
                        .foregroundStyle(PanelPalette.secondary)
                        .monospacedDigit()
                    moduleToggle(group, state: state)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 15)
            }
        }
    }

    private func moduleTitle(_ design: ModuleDesign, fallback: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(design.name ?? fallback).font(.system(size: 13.5, weight: .semibold))
            Text(design.detail).font(.system(size: 12)).foregroundStyle(PanelPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func moduleToggle(_ group: CoreGroupState, state: CoreSnapshot) -> some View {
        Toggle(model.language.text("modules.routing", ModuleDesign(group.id, language: model.language).name ?? group.title), isOn: Binding(
            get: { group.isEnabled }, set: { model.setGroup(group.id, enabled: $0) }
        ))
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.small)
        .fixedSize()
        .disabled(model.busy || state.phase != .installed)
        .accessibilityIdentifier("group-\(group.id)")
    }

    func moduleDetails(_ group: CoreGroupState, state: CoreSnapshot) -> some View {
        let design = ModuleDesign(group.id, language: model.language)
        return VStack(alignment: .leading, spacing: 14) {
            Button {
                focusedModule = nil
            } label: {
                Label(model.language.text("modules.all"), systemImage: "chevron.left")
            }
            .buttonStyle(PanelActionStyle(kind: .link))
            PanelSurface {
                PanelSetting(title: group.title + groupVersion(group), detail: design.detail,
                             symbol: design.symbol, tone: design.tone) {
                    moduleToggle(group, state: state)
                }
                ForEach(group.modules) { module in
                    PanelRule()
                    PanelSetting(title: group.modules.count == 1 ? model.language.text("modules.source") : module.id + " · " + module.version,
                                 detail: moduleStatus(module)) {
                        Text(module.source ?? model.language.text("usage.unknown")).foregroundStyle(PanelPalette.secondary)
                    }
                }
            }
            if group.id == "cro" || group.id == "cee" {
                HStack {
                    Spacer()
                    configurationLink(group.id == "cro" ? .cro : .cee)
                }
            }
            HStack {
                PanelHeading(title: model.language.text("modules.skills"))
                Spacer()
                Text(model.language.text(group.capabilityCount == 1 ? "modules.skill.one" : "modules.skill.other",
                                         Int64(group.capabilityCount)))
                    .font(.system(size: 12)).foregroundStyle(PanelPalette.secondary)
            }
            PanelSurface {
                ForEach(group.modules.flatMap(\.capabilities)) { capability in
                    let owner = group.modules.first { $0.id == capability.module }
                    if capability.id != group.modules.first?.capabilities.first?.id { PanelRule() }
                    PanelSetting(title: ModuleDesign.skillNames(in: model.language)[capability.capability] ?? capability.capability,
                                 detail: capability.entrypoint) {
                        if owner?.needsPresentationTools.contains(capability.capability) == true {
                            PanelStatusBadge(text: model.language.text("modules.missing.presentation"), symbol: "exclamationmark.circle",
                                             color: PanelPalette.warning)
                        } else {
                            PanelStatusBadge(text: owner?.enabled == true ? model.language.text("common.on") : model.language.text("common.off"),
                                             symbol: owner?.enabled == true ? "checkmark" : "minus",
                                             color: owner?.enabled == true ? PanelPalette.positive : PanelPalette.secondary)
                        }
                    }
                }
            }
        }
    }

    private func groupVersion(_ group: CoreGroupState) -> String {
        guard let version = group.modules.first?.version, !version.isEmpty else { return "" }
        return " · " + version
    }

    private func moduleStatus(_ module: CoreModuleState) -> String {
        let status: String
        switch module.native {
        case "ready": status = model.language.text("modules.ready")
        case "disabled": status = model.language.text("common.off")
        case "missing": status = model.language.text("modules.notInstalled")
        default: status = model.language.text("modules.environment")
        }
        if module.dependencies.isEmpty { return status }
        return status + model.language.text("modules.dependencies.suffix") + module.dependencies.joined(separator: ", ")
    }
}

struct PanelTrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.title
            configuration.icon.font(.system(size: 9, weight: .semibold))
        }
    }
}

struct ModuleDesign {
    let name: String?
    let detail: String
    let symbol: String
    let tone: PanelTone

    init(_ id: String, language: PanelLanguage) {
        switch id {
        case "cro": (name, detail, symbol, tone) = ("CRO", language.text("module.cro"), PanelSection.cro.symbol, .blue)
        case "cee": (name, detail, symbol, tone) = ("CEE", language.text("module.cee"), PanelSection.cee.symbol, .teal)
        case "eb": (name, detail, symbol, tone) = ("Editorial Board", language.text("module.eb"), "feather", .purple)
        case "aps": (name, detail, symbol, tone) = ("APS", language.text("module.aps"), "rectangle.on.rectangle", .orange)
        case "bss": (name, detail, symbol, tone) = ("BSS", language.text("module.bss"), "dna", .blue)
        default: (name, detail, symbol, tone) = (nil, language.text("module.other"), "shippingbox", .slate)
        }
    }

    static func skillNames(in language: PanelLanguage) -> [String: String] {
        [
        "resource-director": language.text("skill.resource-director"), "cee-last": language.text("skill.cee-last"),
        "cee-build-skill": language.text("builder.skill"), "cee-build-plugin": language.text("skill.cee-build-plugin"),
        "editorial-board": language.text("skill.editorial-board"), "editorial-editor": language.text("skill.editorial-editor"),
        "academic-slide-design": language.text("skill.academic-slide-design"), "academic-storytelling": language.text("skill.academic-storytelling"),
        "narrated-presentation-production": language.text("skill.narrated-presentation-production"), "powerpoint-production": language.text("skill.powerpoint-production"),
        "presentation-director": language.text("skill.presentation-director"), "presentation-personalization": language.text("skill.presentation-personalization"),
        "scientific-asset-production": language.text("skill.scientific-asset-production"), "bioinformatics-maintenance": language.text("skill.bioinformatics-maintenance"),
        "bioinformatics-pipeline-research": language.text("skill.bioinformatics-pipeline-research"), "bioinformatics-tool-integration": language.text("skill.bioinformatics-tool-integration"),
        "novice-usability-lab": language.text("skill.novice-usability-lab"), "scientific-campaign-orchestrator": language.text("skill.scientific-campaign-orchestrator"),
        "scientific-data-lifecycle": language.text("skill.scientific-data-lifecycle"), "scientific-product-blueprint": language.text("skill.scientific-product-blueprint"),
        "scientific-release-qa": language.text("skill.scientific-release-qa"), "scientific-studio-orchestrator": language.text("skill.scientific-studio-orchestrator"),
        "scientific-validation": language.text("skill.scientific-validation"), "scientific-workbench-ux": language.text("skill.scientific-workbench-ux"),
        "scientific-workflow-composition": language.text("skill.scientific-workflow-composition"), "studio-plugin-maintenance": language.text("skill.studio-plugin-maintenance"),
        ]
    }
}
