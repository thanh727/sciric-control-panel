import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension ControlPanel {
    func cro(_ state: CoreSnapshot) -> some View {
        let enabled = state.groups.first(where: { $0.id == "cro" })?.isEnabled == true
        return VStack(alignment: .leading, spacing: 13) {
            PanelSurface {
                PanelSetting(title: "CRO-FIRST", detail: model.language.text("cro.intro"),
                             symbol: PanelSection.cro.symbol) {
                    if let group = state.groups.first(where: { $0.id == "cro" }) {
                        moduleToggle(group, state: state)
                    }
                }
            }
            automationNote
            HStack {
                PanelHeading(title: model.language.text("cro.orchestration"))
                Spacer()
                if enabled && model.croPolicy != nil {
                    Button(model.language.text("cro.reread")) { model.readCROPolicy() }
                        .buttonStyle(PanelActionStyle(kind: .link))
                        .disabled(model.busy)
                }
            }
            .padding(.top, 4)
            PanelSurface {
                if enabled, let policy = model.croPolicy {
                    PanelSetting(title: model.language.text("cro.workflow.mode"), detail: policy.managed
                                 ? (policy.saved ? model.language.text("cro.workflow.saved") : model.language.text("cro.workflow.default"))
                                 : model.language.text("cro.workflow.standalone")) {
                        Picker(model.language.text("cro.workflow.mode"), selection: Binding(
                            get: { policy.mode }, set: { model.updateCROPolicy($0) }
                        )) {
                            ForEach(CROWorkflowMode.allCases.filter {
                                $0 != .active || policy.active_available || policy.mode == .active
                            }, id: \.self) { mode in
                                Text(mode.label(in: model.language)).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .disabled(model.busy || (!policy.managed && model.profile?.usesDefaultDesktopProfile != true))
                    }
                    PanelRule()
                    PanelSetting(title: model.language.text("label.model"), detail: model.language.text("cro.model.detail")) {
                        Text(policy.default_model).fontWeight(.medium)
                    }
                    PanelRule()
                    PanelSetting(title: model.language.text("cro.default.level"), detail: model.language.text("cro.default.detail")) {
                        Text(policy.default_effort.capitalized).fontWeight(.medium)
                    }
                    PanelRule()
                    PanelSetting(title: model.language.text("cro.maximum"), detail: model.language.text("cro.maximum.detail")) {
                        Picker(model.language.text("cro.maximum"), selection: Binding(
                            get: { policy.max_effort }, set: { model.updateCROCeiling($0) }
                        )) {
                            Text("Medium").tag(CROEffortCeiling.medium)
                            Text("High").tag(CROEffortCeiling.high)
                            Text("Extra High").tag(CROEffortCeiling.xhigh)
                        }
                        .labelsHidden()
                        .disabled(model.busy || (!policy.managed && model.profile?.usesDefaultDesktopProfile != true))
                    }
                } else {
                    PanelSetting(title: model.language.text("cro.policy.current"), detail: model.language.text("cro.policy.suggestion")) {
                        Button(model.language.text("cro.policy.read")) { model.readCROPolicy() }
                            .buttonStyle(PanelActionStyle(kind: .link))
                            .disabled(model.busy || state.phase != .installed || !enabled)
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("cro.codex.session"), detail: model.language.text("cro.codex.session.detail")) {
                    Button(model.codexOpenTitle) { model.openCodex() }.buttonStyle(PanelActionStyle(kind: .link))
                }
            }
            if enabled {
                executionPolicySection
            }
            PanelNote(symbol: "cpu") {
                Text(model.language.text("cro.local.note"))
            }
            croUsageSection
        }
        .task(id: enabled ? state.activeHash : nil) {
            if enabled && state.phase == .installed { model.readCROPolicy() }
        }
    }

    private var executionPolicySection: some View {
        let language = model.language
        return PanelSurface {
            PanelSetting(title: language.text("execution.heading"), detail: language.text("execution.detail")) {
                Button(language.text("execution.read")) { model.readExecutionOptions() }
                    .buttonStyle(PanelActionStyle(kind: .link))
                    .disabled(model.busy)
            }
            if let options = model.executionOptions {
                PanelRule()
                PanelSetting(title: language.text("execution.model"), detail: language.text("execution.model.detail")) {
                    Text(options.advertised.isEmpty ? language.text("execution.unverified") : CoreExecutionPolicy.allowedModel)
                }
                PanelRule()
                PanelSetting(title: language.text("execution.selection")) {
                    Picker(language.text("execution.selection"), selection: Binding(
                        get: { options.preference.selection },
                        set: { selection in
                            var requested = options.preference
                            requested.selection = selection
                            model.updateExecutionPreference(requested)
                        }
                    )) {
                        ForEach(CoreExecutionPolicy.Selection.allCases, id: \.self) { selection in
                            Text(language.text("execution." + selection.rawValue)).tag(selection)
                        }
                    }
                    .labelsHidden()
                    .disabled(model.busy || !options.choices.contains(options.preference.effort))
                }
                PanelRule()
                PanelSetting(title: language.text("execution.effort")) {
                    Picker(language.text("execution.effort"), selection: Binding(
                        get: { options.preference.effort },
                        set: { effort in
                            var requested = options.preference
                            requested.effort = effort
                            model.updateExecutionPreference(requested)
                        }
                    )) {
                        if !options.choices.contains(options.preference.effort) {
                            Text(options.preference.effort.label).tag(options.preference.effort).disabled(true)
                        }
                        ForEach(options.choices, id: \.self) { effort in Text(effort.label).tag(effort) }
                    }
                    .labelsHidden()
                    .disabled(model.busy || options.choices.isEmpty)
                }
            }
        }
    }

    private var croUsageSection: some View {
        let language = model.language
        return VStack(alignment: .leading, spacing: 9) {
            PanelHeading(title: language.text("usage.heading"))
            PanelSurface {
                PanelSetting(title: language.text("usage.source"), detail: language.text("usage.source.detail")) {
                    Button(language.text("usage.refresh")) { model.readCROUsage() }
                        .buttonStyle(PanelActionStyle(kind: .link))
                        .disabled(model.busy)
                }
                PanelRule()
                PanelSetting(title: language.text("usage.period")) {
                    Picker(language.text("usage.period"), selection: $model.croUsageDays) {
                        Text(language.text("usage.today")).tag(1)
                        Text(language.text("usage.days", Int64(7))).tag(7)
                        Text(language.text("usage.days", Int64(30))).tag(30)
                    }
                    .labelsHidden()
                }
                if let report = model.croUsage {
                    PanelRule()
                    usageFilter("usage.project", values: report.recent.compactMap(\.project), selection: $model.croUsageProject)
                    PanelRule()
                    usageFilter("usage.session", values: report.recent.compactMap(\.session), selection: $model.croUsageSession)
                    if model.croUsageQuery == model.currentCROUsageQuery {
                        PanelRule()
                        PanelSetting(title: language.text("usage.responses", Int64(report.response_count)),
                                     detail: language.text("usage.coverage", Int64(report.snapshot_count))) {
                            if let last = report.last_observed, let date = usageDate(last) {
                                Text(date.formatted(.dateTime.locale(language.locale)))
                                    .foregroundStyle(PanelPalette.secondary)
                            }
                        }
                        ForEach(["uncached_input_tokens", "cached_input_tokens", "output_tokens"], id: \.self) { key in
                            let metric = report.metrics[key]
                            PanelRule()
                            PanelSetting(title: language.text("usage.metric." + key),
                                         detail: language.text("usage.measured", Int64(metric?.measured ?? 0),
                                                               Int64(report.response_count))) {
                                Text(usageNumber(metric?.known)).monospacedDigit()
                            }
                        }
                    }
                } else if model.croUsageQuery == model.currentCROUsageQuery {
                    PanelRule()
                    PanelSetting(title: language.text("usage.empty")) { EmptyView() }
                }
                PanelRule()
                PanelSetting(title: language.text("usage.estimate"), detail: language.text("usage.estimate.detail")) {
                    EmptyView()
                }
                PanelRule()
                PanelSetting(title: language.text("usage.account"), detail: language.text("usage.account.detail")) {
                    Button(language.text("usage.account.refresh")) { model.readCodexAccountUsage() }
                        .buttonStyle(PanelActionStyle(kind: .link))
                        .disabled(model.busy)
                }
                if let limits = model.codexAccountUsage?.rateLimits {
                    let credits = limits.credits?.state
                    let availability: String? = switch credits {
                    case .balance(_, let available):
                        language.text(available ? "usage.account.credit_confirmed" : "usage.account.credit_unavailable")
                    default: nil
                    }
                    PanelRule()
                    PanelSetting(title: language.text("usage.account.credits"), detail: availability) {
                        switch credits {
                        case .unlimited: Text(language.text("usage.account.unlimited"))
                        case .balance(let value, _): Text(verbatim: value).monospacedDigit()
                        case .available: Text(language.text("usage.account.credit_available"))
                        case .unavailable: Text(language.text("usage.account.credit_unavailable"))
                        case nil: Text(language.text("usage.unknown"))
                        }
                    }
                    if let window = limits.primary {
                        PanelRule()
                        codexUsageWindow(window, title: "usage.account.primary")
                    }
                    if let window = limits.secondary {
                        PanelRule()
                        codexUsageWindow(window, title: "usage.account.secondary")
                    }
                } else if model.accountUsageRead {
                    PanelRule()
                    PanelSetting(title: language.text("usage.account.empty")) { EmptyView() }
                }
            }
            if let report = model.croUsage, model.croUsageQuery == model.currentCROUsageQuery, !report.recent.isEmpty {
                DisclosureGroup(language.text("usage.details")) {
                    ForEach(report.recent) { response in
                        PanelSetting(title: response.model ?? language.text("usage.unknown"),
                                     detail: usageDate(response.at)?.formatted(.dateTime.locale(language.locale))) {
                            Text(language.text("usage.detail.counts", usageNumber(response.uncached_input_tokens),
                                               usageNumber(response.cached_input_tokens), usageNumber(response.output_tokens)))
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private func usageFilter(_ key: String, values: [String], selection: Binding<String>) -> some View {
        let values = Set(values + [selection.wrappedValue]).subtracting([""]).sorted()
        let title = model.language.text(key)
        return PanelSetting(title: title) {
            Picker(title, selection: selection) {
                Text(model.language.text("usage.all")).tag("")
                ForEach(values, id: \.self) { value in Text(value).tag(value) }
            }
            .labelsHidden()
        }
    }

    private func usageNumber(_ number: Int64?) -> String {
        number.map { $0.formatted(.number.locale(model.language.locale)) } ?? model.language.text("usage.unknown")
    }

    private func usageDate(_ timestamp: String) -> Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: timestamp) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: timestamp)
    }

    private func codexUsageWindow(_ window: CoreCodexAccountUsage.Reading.Window, title: String) -> some View {
        let language = model.language
        let reset = window.resetsAt.map {
            Date(timeIntervalSince1970: Double($0)).formatted(.dateTime.locale(language.locale))
        }
        return PanelSetting(title: language.text(title), detail: reset.map { language.text("usage.account.reset", $0) }) {
            Text((window.usedPercent / 100).formatted(.percent.locale(language.locale)))
                .monospacedDigit()
        }
    }

    func cee(_ state: CoreSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            PanelSurface {
                PanelSetting(title: "CEE-LAST", detail: model.language.text("cee.intro"),
                             symbol: PanelSection.cee.symbol, tone: .teal) {
                    if let group = state.groups.first(where: { $0.id == "cee" }) {
                        moduleToggle(group, state: state)
                    }
                }
            }
            automationNote
            PanelHeading(title: model.language.text("cee.scope")).padding(.top, 4)
            PanelSurface {
                if model.targets.isEmpty {
                    PanelSetting(title: model.language.text("cee.targets.empty"),
                                 detail: model.language.text("cee.targets.empty.detail")) {
                        Button(model.language.text("cee.targets.read")) { model.readTargets() }
                            .buttonStyle(PanelActionStyle(kind: .link))
                            .disabled(state.phase != .installed || model.busy)
                    }
                } else {
                    PanelSetting(title: model.language.text("cee.project"), detail: model.language.text("cee.project.detail")) {
                        Picker(model.language.text("cee.project"), selection: $model.selectedProject) {
                            Text(model.language.text("cee.project.select")).tag(String?.none)
                            ForEach(Set(model.targets.map(\.project)).sorted(), id: \.self) { value in
                                Text(value).tag(Optional(value))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                        .onChange(of: model.selectedProject) {
                            model.selectedTarget = nil
                            model.clearTargetDetails()
                        }
                    }
                    if let project = model.selectedProject {
                        PanelRule()
                        PanelSetting(title: model.language.text("cee.target")) {
                            Picker(model.language.text("cee.target"), selection: $model.selectedTarget) {
                                Text(model.language.text("cee.target.select")).tag(String?.none)
                                ForEach(model.targets.filter { $0.project == project }) { target in
                                    Text(target.id).tag(Optional(target.id))
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 220)
                            .onChange(of: model.selectedTarget) { model.clearTargetDetails() }
                        }
                    }
                }
            }
            PanelHeading(title: model.language.text("cee.target.permissions"))
            PanelSurface {
                if let target = model.targets.first(where: { $0.id == model.selectedTarget && $0.project == model.selectedProject }) {
                    PanelSetting(title: target.id, detail: model.language.text("cee.target.permissions.detail")) {
                        Picker(model.language.text("cee.mode"), selection: Binding(
                            get: { target.mode }, set: { model.changeTarget(target, to: $0) }
                        )) {
                            if !target.allowedModes.contains(target.mode) {
                                Text(target.mode.label(in: model.language) + model.language.text("cee.mode.current")).tag(target.mode).disabled(true)
                            }
                            ForEach(target.allowedModes, id: \.self) { mode in Text(mode.label(in: model.language)).tag(mode) }
                        }
                        .labelsHidden()
                        .disabled(model.busy)
                    }
                    PanelRule()
                    PanelSetting(title: model.language.text("cee.target.history")) {
                        Button(model.language.text("cee.activity.read")) { model.readTarget(target) }
                            .buttonStyle(PanelActionStyle(kind: .link))
                            .disabled(model.busy)
                    }
                    if target.mode != .off {
                        PanelRule()
                        PanelSetting(title: model.language.text("cee.lessons"), detail: model.language.text("cee.lessons.detail")) {
                            Button(model.language.text("cee.lessons.read")) { model.openCEELessons(target) }
                                .buttonStyle(PanelActionStyle(kind: .link))
                                .disabled(model.busy)
                        }
                        PanelRule()
                        PanelSetting(title: model.language.text("cee.retrospective"),
                                     detail: model.language.text("cee.retrospective.detail")) {
                            HStack(spacing: 7) {
                                Button(model.language.text("cee.retrospective.copy")) { model.copyCEERetrospective(target) }
                                Button(model.codexOpenTitle) { model.openCodex() }
                            }
                            .buttonStyle(PanelActionStyle(kind: .link))
                            .disabled(model.busy)
                        }
                    }
                    if let details = model.targetDetails,
                       details.target.id == target.id, details.target.project == target.project {
                        ForEach(Array(details.history.prefix(10).enumerated()), id: \.offset) { row in
                            PanelRule()
                            PanelSetting(title: ceeActivityLabel(row.element.action)) {
                                Text(ceeDate(row.element.at)).foregroundStyle(PanelPalette.secondary)
                                if target.allowedModes.contains(.evolve), row.element.action == "native_verified",
                                   let candidate = row.element.detail?.candidate,
                                   !details.history.prefix(row.offset).contains(where: {
                                       $0.action == "rolled_back" && $0.detail?.candidate == candidate
                                   }) {
                                    Button(model.language.text("cee.rollback.check")) { model.planCEERollback(target, candidate: candidate) }
                                        .buttonStyle(PanelActionStyle(kind: .link))
                                        .disabled(model.busy)
                                }
                            }
                        }
                    }
                } else {
                    PanelSetting(title: model.language.text("cee.target.none"),
                                 detail: model.language.text("cee.knowledge.scope")) { EmptyView() }
                }
            }
            if let details = model.targetDetails, details.target.id == model.selectedTarget,
               details.target.project == model.selectedProject,
               model.targets.contains(where: { $0.id == details.target.id && $0.project == details.target.project }) {
                PanelHeading(title: model.language.text("cee.changes"))
                PanelSurface {
                    if let changes = details.changes {
                        if changes.isEmpty {
                            PanelSetting(title: model.language.text("cee.changes.empty"),
                                         detail: model.language.text("cee.changes.empty.detail")) {}
                        }
                        ForEach(Array(changes.prefix(10))) { change in
                            if change.id != changes.first?.id { PanelRule() }
                            PanelSetting(title: ceeChangeLabel(change),
                                         detail: model.language.text("cee.change.revision", Int64(change.revision))) {
                                Text(ceeDate(change.updated)).foregroundStyle(PanelPalette.secondary)
                            }
                        }
                    } else {
                        PanelSetting(title: model.language.text("cee.changes.unavailable"), detail: model.language.text("cee.changes.retry")) {}
                    }
                }
            }
            if let target = model.targets.first(where: { $0.id == model.selectedTarget && $0.project == model.selectedProject }),
               target.mode != .off {
                ceeVersions(target)
            }
            PanelHint(text: model.language.text("cee.observe.limit"))
            PanelHeading(title: model.language.text("builder.heading"))
            PanelSurface {
                PanelSetting(title: model.language.text("builder.prepare"), detail: model.language.text("builder.prepare.detail"),
                             symbol: "hammer", tone: .teal) {
                    HStack(spacing: 7) {
                        Button(model.language.text("builder.skill")) { model.builderKind = .skill }
                        Button(model.language.text("builder.plugin")) { model.builderKind = .plugin }
                    }
                    .buttonStyle(PanelActionStyle())
                    .disabled(state.phase != .installed || model.busy)
                }
                if let request = model.builderRequest {
                    let kind = request.kind == .skill ? model.language.text("builder.skill") : model.language.text("builder.plugin")
                    let workspace = request.file.deletingLastPathComponent().lastPathComponent
                    PanelRule()
                    PanelSetting(title: builderStatus(request), detail: "\(kind) · \(workspace)") {
                        VStack(alignment: .trailing, spacing: 7) {
                            Button(model.language.text("builder.file")) { model.showLocalItem(request.file) }
                            if request.status == .completed {
                                Button(model.language.text("builder.workspace.open")) {
                                    NSWorkspace.shared.open(request.file.deletingLastPathComponent())
                                }
                            }
                        }.buttonStyle(PanelActionStyle(kind: .link))
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("builder.saved"), detail: model.language.text("builder.saved.detail")) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 7) { builderActions }
                        VStack(alignment: .trailing, spacing: 7) { builderActions }
                    }
                    .buttonStyle(PanelActionStyle(kind: .link))
                    .disabled(model.busy || state.phase != .installed)
                }
                if let native = model.builderHostReceipt {
                    let language = model.language
                    PanelRule()
                    if let failure = native.failure {
                        PanelSetting(title: language.text("builder.native.failed"),
                                     detail: language.text("builder.failure." + failure.rawValue)) {}
                        PanelRule()
                    }
                    PanelSetting(title: language.text("builder.decision"),
                                 detail: language.text("builder.decision.detail",
                                                       language.text("execution." + native.decision.selection.rawValue),
                                                       native.decision.minimum.label, native.decision.ceiling.label)) {
                        Text(native.decision.model + " · " + native.decision.effort.label)
                    }
                    PanelRule()
                    PanelSetting(title: language.text("builder.host.confirmation"),
                                 detail: language.text("builder.provider.unverified")) {
                        Text([native.nativeModel, native.nativeEffort].compactMap { $0 }.joined(separator: " · "))
                    }
                    if let usage = native.usage {
                        PanelRule()
                        PanelSetting(title: language.text("builder.usage.parent"),
                                     detail: language.text("usage.detail.counts",
                                                           usageNumber(usage.inputTokens - usage.cachedInputTokens),
                                                           usageNumber(usage.cachedInputTokens), usageNumber(usage.outputTokens))) {
                            Text(usageNumber(usage.totalTokens)).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var builderActions: some View {
        if let request = model.builderRequest {
            Button(model.language.text("builder.check")) { model.readBuilderRequest(request.file) }
            if model.builderHostReceipt == nil && request.status == .prepared {
                Button(model.language.text("builder.run")) { model.runPreparedBuilder() }
            }
            if let native = model.builderHostReceipt {
                Text(model.language.text("builder.native." + native.status.rawValue))
                if model.builderCanInterrupt {
                    Button(model.language.text("builder.cancel")) { model.interruptBuilder() }
                }
                if model.builderCanResume {
                    Button(model.language.text("builder.resume")) { model.resumeBuilder() }
                }
            }
            if model.builderHostReceipt == nil
                || (model.builderHostReceipt?.status == .failed && model.builderHostReceipt?.turn == nil) {
                if [.prepared, .pending, .blocked, .failed].contains(request.status) {
                    Button(model.language.text("builder.manual")) { model.copyBuilderPrompt() }
                    Button(model.codexOpenTitle) { model.openCodex() }
                }
            }
        }
        Button(model.language.text("builder.choose")) { chooseBuilderRequest() }
    }

    private func builderStatus(_ request: BuilderRequest) -> String {
        switch request.status {
        case .prepared: model.language.text("builder.prepared")
        case .pending: model.language.text("builder.pending")
        case .blocked: model.language.text("builder.blocked", Int64(request.findingCount))
        case .failed: model.language.text("builder.failed")
        case .completed: model.language.text("builder.completed", Int64(request.outputCount))
        case .changed: model.language.text("builder.changed")
        case .previousRelease: model.language.text("builder.previous")
        }
    }

    private func chooseBuilderRequest() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.json]
        picker.allowsMultipleSelection = false
        picker.prompt = model.language.text("cee.activity.status")
        guard let window = NSApp.keyWindow else { return }
        picker.beginSheetModal(for: window) { result in
            guard result == .OK, let file = picker.url else { return }
            model.readBuilderRequest(file)
        }
    }

    private func ceeActivityLabel(_ action: String) -> String {
        switch action {
        case "add": model.language.text("cee.activity.enrolled")
        case "mode": model.language.text("cee.activity.mode")
        case "pause": model.language.text("cee.activity.paused")
        case "resume": model.language.text("common.continue")
        case "restore": model.language.text("cee.activity.resumed")
        case "evolution_policy_updated": model.language.text("cee.activity.policy")
        case "improvement_proposed": model.language.text("cee.activity.proposal")
        case "candidate_validated": model.language.text("cee.activity.tested")
        case "activated": model.language.text("cee.activity.activated")
        case "native_verified": model.language.text("cee.activity.installed")
        case "rolled_back": model.language.text("cee.activity.rollback")
        case "source_adopted": model.language.text("cee.activity.source")
        default: model.language.text("cee.activity.other")
        }
    }

    private func ceeChangeLabel(_ progress: CEEChangeProgress) -> String {
        if progress.reportsValidatedCandidate {
            switch progress.stage {
            case "awaiting_repository_policy": return model.language.text("cee.change.awaiting")
            case "awaiting_release_window": return model.language.text("cee.change.window")
            default: return model.language.text("cee.activity.tested")
            }
        }
        switch progress.stage {
        case "planned": return model.language.text("cee.change.planned")
        case "awaiting_trusted_host": return model.language.text("cee.change.waiting")
        case "blocked": return model.language.text("cee.change.blocked")
        default: return model.language.text("cee.change.unverified")
        }
    }

    func ceeDate(_ value: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value) {
            return date.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().locale(model.language.locale))
        }
        return model.language.text("cee.time.unknown")
    }

    @ViewBuilder
    private func ceeVersions(_ target: CEETarget) -> some View {
        let language = model.language
        PanelHeading(title: language.text("cee.versions.heading"))
        PanelSurface {
            PanelSetting(title: language.text("cee.versions.records")) {
                Button(language.text("cee.versions.read")) {
                    model.readCEEVersionHistory(target, version: model.ceeHistoryVersion)
                }
                .buttonStyle(PanelActionStyle(kind: .link))
                .disabled(model.busy)
            }
            if let history = model.ceeVersionHistory {
                PanelRule()
                if !history.canReadEntries {
                    PanelSetting(title: language.text("cee.versions." + history.availability.rawValue)) {}
                } else {
                    if history.availability == .historyOnly {
                        PanelSetting(title: language.text("cee.versions.historyOnly")) {}
                        PanelRule()
                    }
                    if !model.ceeHistoryVersions.isEmpty {
                        PanelSetting(title: language.text("cee.versions.filter")) {
                            Picker(language.text("cee.versions.filter"), selection: Binding(
                                get: { model.ceeHistoryVersion },
                                set: { model.readCEEVersionHistory(target, version: $0) }
                            )) {
                                Text(language.text("cee.versions.all")).tag("")
                                ForEach(model.ceeHistoryVersions, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .disabled(model.busy)
                        }
                        PanelRule()
                    }
                    if history.entries.isEmpty {
                        PanelSetting(title: language.text("cee.versions.empty")) {}
                    }
                    ForEach(history.entries) { entry in
                        if entry.id != history.entries.first?.id { PanelRule() }
                        DisclosureGroup {
                            ceeVersionEvidence(entry)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(language.text("cee.versions.state." + entry.state.rawValue)).fontWeight(.semibold)
                                Text("\(entry.versionBefore) → \(entry.versionAfter) · \(ceeDate(entry.at))")
                                    .foregroundStyle(PanelPalette.secondary)
                            }
                        }
                        .padding(12)
                    }
                    if history.more {
                        PanelSetting(title: language.text("cee.versions.more")) {}
                    }
                }
            }
        }
    }

    private func ceeVersionEvidence(_ entry: CEEVersionHistory.Entry) -> some View {
        let language = model.language
        return VStack(alignment: .leading, spacing: 6) {
            Text(language.text("cee.versions.problem", entry.problem))
            Text(language.text("cee.versions.change", entry.change))
            Text(language.text("cee.versions.lesson", entry.lesson, Int64(entry.lessonRevision)))
            Text(language.text("cee.versions.evidence", Int64(entry.evidenceCount),
                               language.text("cee.versions.basis." + entry.basis.rawValue)))
            if let baseline = entry.baselineTests, let candidate = entry.candidateTests {
                Text(language.text("cee.versions.tested", Int64(baseline), Int64(candidate)))
            } else {
                Text(language.text("cee.versions.testsPending"))
            }
            if let manifest = entry.manifest {
                Text(language.text("cee.versions.manifest", manifest)).textSelection(.enabled)
            }
            Text(language.text(entry.reviewed ? "cee.versions.reviewed" : "cee.versions.reviewPending"))
            Text(entry.lastReuse.map { language.text("cee.versions.reused", ceeDate($0)) }
                 ?? language.text("cee.versions.noReuse"))
            Text(language.text("cee.versions.outcomePending")).foregroundStyle(PanelPalette.secondary)
        }
        .font(.system(size: 12))
        .padding(.top, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var automationNote: some View {
        if model.backends.contains(where: { ($0.reviewHooks ?? 0) > 0 }) {
            PanelNote(symbol: "lock.shield") {
                ViewThatFits(in: .horizontal) {
                    HStack { automationNoteLabel }
                    VStack(alignment: .leading) { automationNoteLabel }
                }
            }
        }
    }

    @ViewBuilder
    private var automationNoteLabel: some View {
        Text(model.language.text("automation.waiting"))
        Button(model.codexOpenTitle) { model.openCodex() }.buttonStyle(PanelActionStyle(kind: .link))
    }

    func updates(_ state: CoreSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelSurface {
                PanelSetting(title: "SciRIC Control Panel v\(CoreController.panelVersion)",
                             detail: model.language.text("update.panel.publisher"),
                             symbol: "macwindow.badge.plus") {
                    Button(model.language.text("update.panel.choose")) { choosePanelDMG() }.buttonStyle(PanelActionStyle())
                }
                if let update = model.panelUpdate {
                    PanelRule()
                    PanelSetting(title: panelUpdateLabel(update),
                                 detail: model.language.text("update.panel.result", update.build)) {
                        Button(model.language.text("update.finder")) { model.revealPanelUpdate() }
                            .buttonStyle(PanelActionStyle(kind: .link))
                    }
                }
                PanelRule()
                PanelSetting(title: "SciRIC Free Core " + (state.version.map { "v" + $0 } ?? state.phase.label(in: model.language)),
                             detail: model.language.text("update.core.source"), symbol: "shippingbox") {
                    Button(model.language.text("update.core.choose")) { chooseArchive() }.buttonStyle(PanelActionStyle(kind: .primary))
                }
            }
            PanelHeading(title: model.language.text("update.recovery"))
            PanelSurface {
                PanelSetting(title: model.language.text("update.backup"),
                             detail: model.language.text("update.backup.detail"),
                             symbol: "archivebox") {
                    HStack(spacing: 8) {
                        if state.backup != nil {
                            Button(model.language.text("update.backup.show")) { model.showLocalItem(state.backup) }
                                .buttonStyle(PanelActionStyle(kind: .link))
                        }
                        Button(model.language.text("update.backup.save")) { model.backupRouting() }
                            .buttonStyle(PanelActionStyle())
                            .disabled(state.phase != .installed)
                    }
                }
                if state.canRestoreRouting {
                    PanelRule()
                    PanelSetting(title: model.language.text("update.restore")) {
                        Button(model.language.text("update.restore.button")) { model.confirmation = .restore }.buttonStyle(PanelActionStyle())
                    }
                } else if state.backup != nil && state.phase == .installed {
                    PanelRule()
                    PanelSetting(title: model.language.text("update.restore.unavailable"),
                                 detail: state.version == CoreController.coreVersion
                                    ? model.language.text("update.restore.new")
                                    : model.language.text("update.restore.support")) {}
                }
                PanelRule()
                PanelSetting(title: model.language.text("update.previous"),
                             detail: state.previousHash.map { "SHA-256 " + String($0.prefix(12)) } ?? model.language.text("update.previous.none"),
                             symbol: "arrow.uturn.backward") {
                    Button(model.language.text("update.previous.restore")) { model.confirmation = .rollback }
                        .buttonStyle(PanelActionStyle())
                        .disabled(state.previousHash == nil)
                }
            }
            PanelHeading(title: model.language.text("update.maintenance"))
            PanelSurface {
                PanelSetting(title: state.phase == .installed ? model.language.text("update.reinstall") : model.language.text("update.repair"),
                             detail: model.language.text("update.repair.detail")) {
                    Button(state.phase == .installed ? model.language.text("update.reinstall.button") : model.language.text("update.repair.button")) {
                        if state.phase == .installed { model.confirmation = .reinstall }
                        else { model.resumeSetup(); model.section = .overview }
                    }.buttonStyle(PanelActionStyle())
                }
            }
            PanelNote(symbol: "checkmark.shield") {
                Text(model.language.text("update.repair.note"))
            }
        }
        .disabled(model.busy)
    }

    func diagnostics(_ state: CoreSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(model.language.text("diagnostics.intro"))
                    .foregroundStyle(PanelPalette.secondary)
                Spacer()
                Button { model.refresh() } label: { Label(model.language.text("diagnostics.refresh"), systemImage: "arrow.clockwise") }
                    .buttonStyle(PanelActionStyle(kind: .primary)).disabled(model.busy)
            }
            PanelSurface {
                PanelSetting(title: "Codex", detail: model.codexStatus.text, symbol: "display") {
                    Button(model.language.text("diagnostics.both")) { model.probeNative() }
                        .buttonStyle(PanelActionStyle(kind: .link)).disabled(model.busy)
                }
                PanelRule()
                PanelSetting(title: "Free Core " + (state.version.map { "· v" + $0 } ?? ""),
                             detail: state.dependencyState ? model.language.text("diagnostics.dependencies.ready") : model.language.text("diagnostics.dependencies.check"),
                             symbol: "square.stack.3d.up") {
                    if state.phase != .installed || !state.dependencyState {
                        Button(model.language.text("diagnostics.setup")) { model.resumeSetup(); model.section = .overview }
                            .buttonStyle(PanelActionStyle(kind: .link)).disabled(model.busy)
                    } else {
                        PanelStatusBadge(text: state.phase.label(in: model.language), symbol: "checkmark.circle", color: PanelPalette.positive)
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("diagnostics.tools"), detail: state.missingRequired.isEmpty
                             ? model.language.text("diagnostics.tools.detail")
                             : toolNames(state.missingRequired), symbol: "shippingbox", tone: .teal) {
                    diagnosticStatus(state.missingRequired.isEmpty)
                }
                PanelRule()
                PanelSetting(title: model.language.text("setup.presentation"), detail: model.language.text("diagnostics.presentation.detail"),
                             symbol: "rectangle.on.rectangle", tone: .orange) {
                    diagnosticStatus(!state.missingOptional.contains(where: { $0 != "git" }))
                }
                if state.phase == .installed && (!state.moduleInventoryComplete || !state.groupsNeedingAttention.isEmpty) {
                    PanelRule()
                    let groups = state.groupsNeedingAttention.map(\.title).joined(separator: ", ")
                    PanelSetting(title: model.language.text("diagnostics.modules"), detail: state.moduleInventoryComplete
                                 ? groups : model.language.text("diagnostics.modules.detail"), symbol: "square.stack.3d.up") {
                        Button(model.language.text("diagnostics.modules.show")) { model.section = .modules }
                            .buttonStyle(PanelActionStyle(kind: .link))
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("setup.done.automation"), detail: model.hookStatus, symbol: "bolt", tone: .purple) {
                    Button(model.codexOpenTitle) { model.openCodex() }.buttonStyle(PanelActionStyle(kind: .link))
                }
                ForEach(state.externalCollectors) { diagnostic in
                    PanelRule()
                    PanelSetting(title: model.language.text("diagnostics.collector", diagnostic.collector.rawValue.uppercased()),
                                 detail: model.language.text("diagnostics.collector." + diagnostic.status.rawValue),
                                 symbol: "clock.arrow.circlepath") {
                        if let profile = model.profile {
                            Button(model.language.text("diagnostics.config.finder")) {
                                model.showLocalItem(diagnostic.collector.definition(in: profile.home))
                            }.buttonStyle(PanelActionStyle(kind: .link))
                        }
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("diagnostics.cee"), detail: model.language.text("diagnostics.cee.detail"),
                             symbol: PanelSection.cee.symbol, tone: .teal) {
                    Button(model.language.text("diagnostics.config")) { model.section = .cee }.buttonStyle(PanelActionStyle(kind: .link))
                }
            }
            if !model.backends.isEmpty {
                PanelHeading(title: model.language.text("diagnostics.discovery"))
                PanelSurface {
                    ForEach(model.backends, id: \.name) { backend in
                        if backend.name != model.backends.first?.name { PanelRule() }
                        PanelSetting(title: "Codex \(backend.name)",
                                     detail: backend.trustedHooks.map {
                                         model.language.text("diagnostics.native.hooks", Int64($0), Int64(backend.reviewHooks ?? 0))
                                     }) {
                            Text(backend.enabledEntries.map { model.language.text("diagnostics.native.discovery", Int64($0), Int64(backend.duplicateEntries ?? 0)) }
                                 ?? model.language.text("usage.unknown")).foregroundStyle(PanelPalette.secondary)
                        }
                    }
                }
            }
            if state.portableRuntimeAvailable || state.runtimePathLinked {
                PanelSurface {
                    VStack(alignment: .leading, spacing: 7) { runtimeLink(state) }.padding(15)
                }
            }
            if !state.missingOptional.isEmpty { optionalTools(state) }
            PanelHeading(title: model.language.text("diagnostics.support"))
            PanelSurface {
                PanelSetting(title: model.language.text("diagnostics.report"), detail: model.language.text("diagnostics.report.detail"),
                             symbol: "doc.text") {
                    Button(model.language.text("diagnostics.report.show")) { model.showReport = true }.buttonStyle(PanelActionStyle())
                }
            }
        }
    }

    private func diagnosticStatus(_ ready: Bool) -> some View {
        PanelStatusBadge(text: ready ? model.language.text("diagnostics.ready") : model.language.text("diagnostics.missing"),
                         symbol: ready ? "checkmark.circle" : "exclamationmark.circle",
                         color: ready ? PanelPalette.positive : PanelPalette.warning)
    }

    private func optionalTools(_ state: CoreSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeading(title: model.language.text("setup.install.optional"))
            PanelSurface {
                if state.missingOptional.contains("git") {
                    PanelSetting(title: "Git", detail: model.language.text("diagnostics.git.detail")) {
                        Button(model.language.text("diagnostics.git.open")) { model.installGit() }
                            .buttonStyle(PanelActionStyle()).disabled(model.busy)
                    }
                }
                if state.missingOptional.contains("soffice") {
                    if state.missingOptional.contains("git") { PanelRule() }
                    PanelSetting(title: "LibreOffice", detail: model.language.text("diagnostics.libreoffice.detail")) {
                        Button(model.language.text("diagnostics.libreoffice.get")) { model.openURL(RuntimeProvisioner.libreOfficeURL.absoluteString) }
                            .buttonStyle(PanelActionStyle())
                    }
                }
                if state.missingOptional.contains(where: { $0 == "pdftoppm" || $0 == "pdftotext" }) {
                    if state.missingOptional.contains("git") || state.missingOptional.contains("soffice") { PanelRule() }
                    PanelSetting(title: "Poppler", detail: model.hasHomebrew
                        ? model.language.text("diagnostics.poppler.detail")
                        : model.language.text("diagnostics.brew.detail")) {
                        Button(model.hasHomebrew ? model.language.text("diagnostics.poppler.install") : model.language.text("diagnostics.brew.open")) { model.installPoppler() }
                            .buttonStyle(PanelActionStyle()).disabled(model.busy)
                    }
                }
            }
        }
    }

    func preferences(_ state: CoreSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PanelSurface {
                PanelSetting(title: model.language.text("language.title"),
                             detail: model.language.text("language.details"), symbol: "globe") {
                    languagePicker.labelsHidden()
                }
                PanelRule()
                PanelSetting(title: model.language.text("settings.guide"), symbol: "book") {
                    Button(model.language.text("settings.guide.open")) { model.openQuickStart() }
                        .buttonStyle(PanelActionStyle(kind: .link))
                }
                PanelRule()
                PanelSetting(title: model.language.text("settings.updates"), detail: model.language.text("settings.updates.detail"),
                             symbol: "arrow.clockwise") {
                    Button(model.language.text("settings.updates.open")) { model.section = .updates }.buttonStyle(PanelActionStyle(kind: .link))
                }
                PanelRule()
                PanelSetting(title: model.language.text("settings.notifications"),
                             detail: model.language.text("settings.notifications.detail"),
                             symbol: "bell", tone: .teal) {
                    HStack(spacing: 8) {
                        if model.issueNotifications && model.notificationsBlocked {
                            Button(model.language.text("settings.notifications.open")) {
                                model.openURL("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
                            }.buttonStyle(PanelActionStyle(kind: .link))
                        }
                        Toggle(model.language.text("settings.notifications"), isOn: Binding(get: { model.issueNotifications },
                                                                    set: model.setIssueNotifications))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(model.requestingNotificationPermission)
                    }
                }
                PanelRule()
                PanelSetting(title: model.language.text("settings.appearance"), detail: model.language.text("settings.appearance.detail"), symbol: "circle.lefthalf.filled") {
                    Picker(model.language.text("settings.appearance"), selection: $appearance) {
                        Text(model.language.text("language.system")).tag("system")
                        Text(model.language.text("settings.appearance.light")).tag("light")
                        Text(model.language.text("settings.appearance.dark")).tag("dark")
                    }.labelsHidden()
                }
            }
            PanelHeading(title: model.language.text("setup.local.data"))
            PanelSurface {
                if let profile = model.profile {
                    PanelSetting(title: model.language.text("settings.data.sciric"), detail: model.language.text("settings.data.sciric.detail")) {
                        Button(model.language.text("settings.data.finder")) { model.showLocalItem(profile.state) }
                            .buttonStyle(PanelActionStyle(kind: .link))
                    }
                    PanelRule()
                    PanelSetting(title: model.language.text("settings.data.codex"), detail: model.language.text("settings.data.codex.detail")) {
                        Button(model.language.text("settings.data.finder")) { model.showLocalItem(profile.codexHome) }
                            .buttonStyle(PanelActionStyle(kind: .link))
                    }
                    PanelRule()
                }
                PanelSetting(title: model.language.text("nav.diagnostics"), detail: model.language.text("settings.diagnostics.detail")) {
                    Button(model.language.text("settings.diagnostics.open")) { model.section = .diagnostics }.buttonStyle(PanelActionStyle(kind: .link))
                }
            }
            PanelHeading(title: model.language.text("settings.uninstall"))
            PanelSurface {
                PanelSetting(title: model.language.text("settings.uninstall.core"), detail: model.language.text("settings.uninstall.core.detail")) {
                    Button(model.language.text("settings.uninstall.core.button"), role: .destructive) { model.confirmation = .uninstall }
                        .buttonStyle(PanelActionStyle())
                        .disabled(model.busy || state.activeHash == nil)
                }
                PanelRule()
                PanelSetting(title: model.language.text("settings.uninstall.panel"), detail: model.language.text("settings.uninstall.panel.detail")) {
                    Button(model.language.text("settings.uninstall.finder")) { model.confirmation = .revealApp }
                        .buttonStyle(PanelActionStyle())
                }
            }
        }
    }

    @ViewBuilder
    func runtimeLink(_ state: CoreSnapshot) -> some View {
        if state.portableRuntimeAvailable || state.runtimePathLinked {
            Toggle(model.language.text("runtime.link"), isOn: Binding(
                get: { state.runtimePathLinked }, set: model.linkRuntime
            ))
            .toggleStyle(.switch)
            .disabled(model.busy || (state.phase != .installed && !state.runtimePathLinked))
            PanelHint(text: model.language.text("runtime.link.detail"))
        }
    }

    private func choosePanelDMG() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.diskImage]
        panel.prompt = model.language.text("update.panel.verify")
        panel.message = model.language.text("update.panel.sidecar")
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { result in
            if result == .OK, let file = panel.url { model.inspectPanelUpdate(file) }
        }
    }

    private func panelUpdateLabel(_ update: CorePanelUpdate) -> String {
        switch update.relation {
        case .newer: model.language.text("update.panel.newer", update.version)
        case .same: model.language.text("update.panel.same", update.version)
        case .older: model.language.text("update.panel.older", update.version)
        }
    }

    private func toolNames(_ values: [String]) -> String {
        values.isEmpty ? model.language.text("common.none") : values.joined(separator: ", ")
    }
}
