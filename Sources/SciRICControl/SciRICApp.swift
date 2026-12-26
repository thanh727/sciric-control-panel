import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ControlPanel: View {
    @StateObject var model: PanelModel
    var focusedModule: String? {
        get { model.focusedModule }
        nonmutating set { model.focusedModule = newValue }
    }

    init(model: PanelModel? = nil) {
        _model = StateObject(wrappedValue: model ?? PanelModel())
    }
    @AppStorage("panel.appearance") var appearance = "system"

    enum Confirmation: String, Identifiable {
        case reinstall, rollback, restore, uninstall, revealApp
        var id: Self { self }

        func title(in language: PanelLanguage) -> String {
            switch self {
            case .reinstall: language.text("confirm.reinstall.title")
            case .rollback: language.text("confirm.rollback.title")
            case .restore: language.text("confirm.restore.title")
            case .uninstall: language.text("confirm.uninstall.title")
            case .revealApp: language.text("confirm.revealApp.title")
            }
        }

        func message(in language: PanelLanguage) -> String {
            switch self {
            case .reinstall: language.text("confirm.reinstall.body")
            case .rollback: language.text("confirm.rollback.body")
            case .restore: language.text("confirm.restore.body")
            case .uninstall: language.text("confirm.uninstall.body")
            case .revealApp: language.text("confirm.revealApp.body")
            }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let compact = width <= 730
            if compact {
                VStack(spacing: 0) {
                    compactNavigation
                    PanelRule()
                    workspace(padding: 16)
                }
            } else {
                HStack(spacing: 0) {
                    sidebar(narrow: width <= 835)
                        .frame(width: width <= 835 ? 172 : 195)
                    Rectangle().fill(PanelPalette.border).frame(width: 1)
                    workspace(padding: width <= 835 ? 19 : 26)
                }
            }
        }
        .frame(minWidth: 530, minHeight: 480)
        .background(PanelPalette.background)
        .foregroundStyle(PanelPalette.text)
        .font(.system(size: 13))
        .tint(PanelPalette.control)
        .environment(\.locale, model.language.locale)
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .background(alignment: .topLeading) {
            Button(model.language.text("overview.check")) { model.refresh() }
                .keyboardShortcut("r", modifiers: .command)
                .frame(width: 0, height: 0).clipped()
                .accessibilityHidden(true)
                .disabled(model.busy)
        }
        .onAppear {
            if model.snapshot == nil { model.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.snapshot != nil { model.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            model.clearCEELessonPreview()
            model.clearCEEVersionHistory()
        }
        .onChange(of: model.section) {
            model.dismissStatus()
            if model.section != .modules { focusedModule = nil }
            if model.snapshot?.phase == .installed {
                if model.section == .cee { model.readTargets() }
                if model.section == .cro { model.readCROPolicy() }
            }
        }
        .sheet(item: $model.confirmation) { confirmation in
            confirmationSheet(confirmation)
        }
        .sheet(isPresented: Binding(get: { model.builderKind != nil }, set: {
            if !$0 && !model.busy { model.builderKind = nil }
        })) {
            builderSheet
        }
        .sheet(isPresented: Binding(get: { model.lessonTarget != nil }, set: {
            if !$0 && !model.busy { model.closeCEELessons() }
        })) {
            ceeLessonsSheet
        }
        .sheet(isPresented: Binding(get: { model.ceeRollbackPlan != nil }, set: {
            if !$0 { model.dismissCEERollback() }
        })) {
            if let plan = model.ceeRollbackPlan {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.language.text("cee.rollback.heading")).font(.title2).accessibilityAddTraits(.isHeader)
                    Text("\(plan.project) · \(plan.package)")
                    LabeledContent(model.language.text("cee.rollback.target"), value: plan.target)
                    Text(model.language.text("cee.rollback.versions", plan.activeVersion, plan.priorVersion))
                    PanelHint(text: model.language.text("cee.rollback.detail"))
                    HStack {
                        Spacer()
                        Button(model.language.text("common.close")) { model.dismissCEERollback() }.keyboardShortcut(.cancelAction)
                        Button(model.language.text("cee.retrospective.copy")) { model.copyCEERollback() }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(22)
                .frame(minWidth: 440)
            }
        }
        .sheet(isPresented: $model.showReport) {
            VStack(alignment: .leading, spacing: 15) {
                Text(model.language.text("diagnostics.report.title")).font(.title2).accessibilityAddTraits(.isHeader)
                PanelHint(text: model.language.text("diagnostics.report.scope"))
                ScrollView {
                    Text(model.supportReport)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack {
                    Spacer()
                    Button(model.language.text("common.close")) { model.showReport = false }.keyboardShortcut(.cancelAction)
                    Button(model.language.text("diagnostics.report.save")) { exportReport() }.buttonStyle(.borderedProminent)
                }
            }
            .padding(22)
            .frame(minWidth: 500, minHeight: 360)
        }
    }

    private func workspace(padding: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                pageHeader
                if model.onboarding || model.snapshot?.phase == .missing {
                    languagePicker.frame(maxWidth: 245, alignment: .leading)
                }
                notices
                if let state = model.snapshot {
                    if model.onboarding {
                        setupView(state)
                    } else {
                        content(state)
                    }
                } else if !model.busy && model.failure == nil {
                    PanelCard(title: model.language.text("overview.check"), symbol: "stethoscope") {
                        PanelHint(text: model.language.text("diagnostics.read.detail"))
                        Button(model.language.text("common.check")) { model.refresh() }
                    }
                }
            }
            .frame(maxWidth: 1050)
            .padding(.horizontal, padding)
            .padding(.top, 22)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .id(model.onboarding ? "setup-\(model.setup.rawValue)" : focusedModule ?? model.section?.rawValue ?? "overview")
        .background(PanelPalette.background)
    }

    private var pageHeader: some View {
        let title = model.onboarding ? model.language.text("setup.title") : (model.section ?? .overview).title(in: model.language)
        return ViewThatFits(in: .horizontal) {
            HStack {
                pageTitle(title)
                Spacer(minLength: 12)
                codexIndicator.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                pageTitle(title)
                codexIndicator
            }
        }
        .frame(minHeight: 30)
        .padding(.bottom, 4)
    }

    private func pageTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 21, weight: .semibold))
            .tracking(-0.62)
            .accessibilityAddTraits(.isHeader)
    }

    private var codexIndicator: some View {
        let status = model.codexStatus
        return HStack(spacing: 7) {
            Circle()
                .fill(status.positive ? PanelPalette.positive : PanelPalette.warning)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(status.text)
                .font(.system(size: 12))
                .foregroundStyle(PanelPalette.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func sidebar(narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    PanelLogo(width: narrow ? 130 : 136)
                        .padding(.leading, 5)
                        .padding(.bottom, 16)
                    if model.onboarding {
                        ForEach(PanelModel.Setup.allCases, id: \.self) { step in
                            setupStep(step)
                        }
                    } else {
                        navigation(.overview)
                        navigation(.modules)
                        railCaption(model.language.text("nav.services"))
                        navigation(.cro)
                        navigation(.cee)
                        railCaption(model.language.text("nav.system"))
                        navigation(.updates)
                        navigation(.diagnostics)
                        navigation(.preferences)
                    }
                }
                .padding(.horizontal, narrow ? 9 : 12)
                .padding(.top, 19)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            sidebarFooter
                .padding(.horizontal, narrow ? 9 : 12)
                .padding(.bottom, 14)
        }
        .background(
            LinearGradient(colors: [PanelPalette.sidebarTop, PanelPalette.sidebar],
                           startPoint: .topLeading, endPoint: .center)
        )
    }

    private var compactNavigation: some View {
        VStack(alignment: .trailing, spacing: 6) {
            compactNavigationRow
            if model.profiles.count > 1 {
                profilePicker.frame(maxWidth: 260)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .background(PanelPalette.sidebar)
    }

    private var compactNavigationRow: some View {
        HStack(spacing: 14) {
            PanelLogo(width: 97)
            Spacer(minLength: 8)
            if model.onboarding {
                Text(model.language.text("setup.step.indicator", Int64(model.setup.rawValue), model.setup.title(in: model.language)))
                    .foregroundStyle(PanelPalette.accent)
            } else {
                Picker(model.language.text("nav.picker"), selection: Binding(
                    get: { model.section ?? .overview },
                    set: { selectSection($0) }
                )) {
                    ForEach(PanelSection.allCases) { section in
                        Label(section.title(in: model.language), systemImage: section.symbol).tag(section)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
            }
        }
    }

    private func railCaption(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.35)
            .foregroundStyle(PanelPalette.secondary)
            .padding(.top, 13)
            .padding(.bottom, 3)
            .padding(.horizontal, 10)
            .accessibilityAddTraits(.isHeader)
    }

    private func navigation(_ section: PanelSection) -> some View {
        let selected = model.section == section
        return Button { selectSection(section) } label: {
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(PanelPalette.accent)
                    .frame(width: 17)
                    .accessibilityHidden(true)
                Text(section.title(in: model.language))
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? PanelPalette.accent : PanelPalette.text)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .background(selected ? PanelPalette.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("navigation-" + section.rawValue)
    }

    private func selectSection(_ section: PanelSection) {
        if section == .modules { focusedModule = nil }
        model.section = section
    }

    private func setupStep(_ step: PanelModel.Setup) -> some View {
        let selected = step == model.setup
        let complete = step.rawValue < model.setup.rawValue
        return Label(step.title(in: model.language), systemImage: complete ? "checkmark.circle" : selected ? "largecircle.fill.circle" : "circle")
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .foregroundStyle(complete ? PanelPalette.positive : selected ? PanelPalette.accent : PanelPalette.secondary)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(selected ? PanelPalette.highlight : .clear, in: RoundedRectangle(cornerRadius: 9))
            .accessibilityValue(model.language.text(complete ? "setup.step.completed" : selected ? "setup.step.current" : "setup.step.pending"))
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelRule()
            Text("SciRIC Control Panel · \(CoreController.panelVersion)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(PanelPalette.secondary)
                .padding(.horizontal, 4)
            if model.profiles.count > 1 {
                profilePicker
            } else if let profile = model.profile {
                Text(model.language.text(profile.label))
                    .font(.system(size: 11.5))
                    .foregroundStyle(PanelPalette.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    private var profilePicker: some View {
        Picker(model.language.text("profile.picker"), selection: Binding(get: { model.profileIndex }, set: model.selectProfile)) {
            ForEach(model.profiles.indices, id: \.self) { index in
                Text(model.language.text(model.profiles[index].label)).tag(index)
            }
        }
        .labelsHidden()
        .disabled(model.busy)
        .accessibilityIdentifier("profile-picker")
    }

    var languagePicker: some View {
        Picker(model.language.text("language.title"), selection: $model.language) {
            ForEach(PanelLanguage.allCases) { choice in
                Text(model.language.text("language." + choice.rawValue)).tag(choice)
            }
        }
        .accessibilityIdentifier("panel-language")
    }

    func confirmationSheet(_ confirmation: Confirmation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelIcon(symbol: confirmation == .uninstall ? "trash" : "checkmark.shield",
                      tone: confirmation == .uninstall ? .rose : .blue)
            Text(confirmation.title(in: model.language)).font(.system(size: 20, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(confirmation.message(in: model.language))
                .foregroundStyle(PanelPalette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button(model.language.text("common.close")) { model.confirmation = nil }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(PanelActionStyle())
                Button(confirmation == .uninstall ? model.language.text("confirm.uninstall.button") : model.language.text("common.continue"),
                       role: confirmation == .uninstall ? .destructive : nil) {
                    model.confirmation = nil
                    switch confirmation {
                    case .reinstall: model.install()
                    case .rollback: model.rollback()
                    case .restore: model.restore()
                    case .uninstall: model.uninstall()
                    case .revealApp: model.showLocalItem(Bundle.main.bundleURL)
                    }
                }
                .buttonStyle(PanelActionStyle(kind: confirmation == .uninstall ? .normal : .primary))
            }
        }
        .padding(23)
        .frame(width: 396)
        .background(PanelPalette.background)
    }

    @ViewBuilder
    private var notices: some View {
        if model.busy && !(model.onboarding && model.installStage != nil) {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.operation).font(.callout)
                Spacer()
                if model.canCancel {
                    Button(model.language.text("common.cancel")) { model.cancelPreparation() }
                }
            }
            .padding(13)
            .background(PanelPalette.inset, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)
        }
        if let failure = model.failure {
            PanelCard(title: model.language.text("common.needsAttention"), symbol: "exclamationmark.triangle") {
                Text(failure)
                HStack {
                    Button(model.language.text("common.retry")) { model.retryOperation() }.disabled(model.busy)
                    Button(model.language.text("common.dismiss")) { model.dismissFailure() }
                }
            }
        } else if let status = model.status {
            PanelHint(text: status, symbol: "checkmark.circle")
        }
    }

    @ViewBuilder
    private func content(_ state: CoreSnapshot) -> some View {
        Group {
            switch model.section ?? .overview {
            case .overview: overview(state)
            case .modules:
                if let focusedModule, let group = state.groups.first(where: { $0.id == focusedModule }) {
                    moduleDetails(group, state: state)
                } else {
                    modules(state)
                }
            case .cro: cro(state)
            case .cee: cee(state)
            case .updates: updates(state)
            case .diagnostics: diagnostics(state)
            case .preferences: preferences(state)
            }
        }
    }

    private var builderSheet: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(model.builderKind == .skill ? model.language.text("builder.skill") : model.language.text("builder.plugin"))
                .font(.title2).accessibilityAddTraits(.isHeader)
            PanelHint(text: model.language.text("builder.goal.detail"))
            languagePicker.frame(maxWidth: 235, alignment: .leading)
            HStack {
                Button(model.language.text("builder.folder.choose")) { selectBuilderWorkspace() }
                if let directory = model.builderWorkspace {
                    Text(directory.lastPathComponent).truncationMode(.middle)
                }
            }
            TextField(model.language.text("builder.goal"), text: $model.builderGoal, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(3...5)
            if let failure = model.failure {
                PanelHint(text: failure, symbol: "exclamationmark.triangle")
            }
            if model.busy {
                ProgressView(model.operation)
            }
            HStack {
                Spacer()
                Button(model.language.text("common.close")) { model.builderKind = nil }.keyboardShortcut(.cancelAction)
                    .disabled(model.busy)
                Button(model.language.text("builder.prepare.manual")) { model.prepareBuilder() }.buttonStyle(.bordered)
                    .disabled(model.busy || model.builderWorkspace == nil ||
                              model.builderGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              model.builderGoal.count > 3000)
                Button(model.language.text("builder.run")) { model.runBuilder() }.buttonStyle(.borderedProminent)
                    .disabled(model.busy || model.builderHostReceipt?.status == .running || model.builderWorkspace == nil ||
                              model.builderGoal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              model.builderGoal.count > 3000)
            }
        }
        .padding(22)
        .frame(minWidth: 470)
        .interactiveDismissDisabled(model.busy)
    }

    private var ceeLessonsSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.language.text("cee.lessons")).font(.title2).accessibilityAddTraits(.isHeader)
            if let target = model.lessonTarget {
                Text("\(target.project) · \(target.id)").foregroundStyle(PanelPalette.secondary)
            }
            if model.lessonTopics.isEmpty {
                TextField(model.language.text("cee.topics.identifier"), text: $model.lessonThread)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.busy)
            } else {
                Picker(model.language.text("cee.topics.choose"), selection: $model.lessonThread) {
                    Text(model.language.text("cee.topics.choose")).tag("")
                    ForEach(model.lessonTopics) { topic in
                        let date = Date(timeIntervalSince1970: Double(topic.updated))
                        Text(date.formatted(.dateTime.locale(model.language.locale)) + " · " + topic.id.prefix(8))
                            .tag(topic.id)
                    }
                }
                .disabled(model.busy)
            }
            PanelHint(text: model.language.text("cee.topics.binding"))
            if let retrospective = model.retrospective {
                PanelHint(text: model.language.text("cee.retrospective.result." + retrospective.status))
            }
            if let progress = model.retrospectiveProgress {
                ceeRetrospectiveReadout(progress)
            }
            if let assessment = model.retrospectiveAssessment {
                PanelHint(text: model.language.text("cee.retrospective.assessment." + assessment.status))
            }
            if let failure = model.failure {
                PanelHint(text: failure, symbol: "exclamationmark.triangle")
            }
            if let preview = model.lessonPreview {
                if preview.lessons.isEmpty {
                    Text(model.language.text("cee.lessons.empty"))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(preview.lessons) { lesson in
                                Text(model.language.text("cee.lessons.revision", Int64(lesson.revision))).font(.headline)
                                Text(verbatim: lesson.guidance).textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 280)
                    if preview.more { Text(model.language.text("cee.lessons.limit")) }
                }
            }
            if model.busy { ProgressView(model.operation) }
            Toggle(model.language.text("cee.retrospective.full"), isOn: $model.retrospectiveFull)
                .disabled(model.busy || !allowsFullRetrospective)
            if model.retrospectiveProgress?.run != nil {
                let unresolved = model.retrospectiveProgress?.assessmentUnresolved == true
                PanelSetting(title: model.language.text("cee.retrospective.assess"),
                             detail: model.language.text(unresolved
                                ? "cee.retrospective.assessment.uncertain" : "cee.retrospective.assess.detail")) {
                    Button(model.language.text("cee.retrospective.assess.button")) { model.assessCEERetrospective() }
                        .disabled(model.busy || unresolved)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack {
                    Spacer()
                    ceeRetrospectiveButtons
                }
                VStack(alignment: .trailing, spacing: 8) {
                    ceeRetrospectiveButtons
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(22)
        .frame(minWidth: 480)
        .task { model.readCEETopics() }
        .onChange(of: model.lessonThread) { model.clearCEELessonPreview() }
        .interactiveDismissDisabled(model.busy)
    }

    private var allowsFullRetrospective: Bool {
        switch model.retrospectiveProgress?.state {
        case .notStarted, .complete, .visibleComplete, .noNewContext, .abandoned: true
        default: false
        }
    }

    @ViewBuilder
    private var ceeRetrospectiveButtons: some View {
        let disabled = model.busy || model.lessonThread.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Button(model.language.text("common.close")) { model.closeCEELessons() }.keyboardShortcut(.cancelAction)
            .disabled(model.busy)
        Button(model.language.text("cee.retrospective.read")) { model.readCEERetrospective() }
            .disabled(disabled)
        Button(model.language.text("cee.retrospective.start")) { model.startCEERetrospective() }
            .disabled(disabled || model.retrospectiveProgress?.state == .otherScope
                      || model.retrospectiveProgress?.state == .unavailable)
        Button(model.language.text("cee.lessons.verify")) { model.readCEELessons() }.buttonStyle(.borderedProminent)
            .disabled(disabled)
    }

    private func ceeRetrospectiveReadout(_ progress: CEERetrospectiveProgress) -> some View {
        let language = model.language
        return PanelSurface {
            VStack(alignment: .leading, spacing: 5) {
                Text(language.text("cee.retrospective.checkpoint.local")).foregroundStyle(PanelPalette.secondary)
                Text(language.text("cee.retrospective.checkpoint." + progress.state.rawValue)).fontWeight(.semibold)
                if let mode = progress.mode {
                    Text(language.text("cee.retrospective.mode." + mode.rawValue))
                    if mode != .visible, let planned = progress.plannedTurns, let processed = progress.processedTurns {
                        Text(language.text("cee.retrospective.turns", Int64(processed), Int64(planned)))
                    }
                }
                if let windows = progress.windows {
                    Text(language.text("cee.retrospective.windows", Int64(windows)))
                }
                if progress.windowIssued == true {
                    Text(language.text("cee.retrospective.outstanding"))
                }
                if let updated = progress.lastCompletedAt {
                    Text(language.text("cee.retrospective.last", ceeDate(updated)))
                }
                if let findings = progress.topicFindings, let validated = progress.topicValidatedLinks {
                    Text(language.text("cee.retrospective.findings", Int64(findings), Int64(validated)))
                        .foregroundStyle(PanelPalette.secondary)
                }
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }

    private func selectBuilderWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = model.language.text("builder.project.choose")
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { result in
            if result == .OK { model.builderWorkspace = panel.url }
        }
    }

    func chooseArchive() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = model.language.text("update.zip.verify")
        panel.message = model.language.text("update.zip.detail")
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { result in
            if result == .OK, let archive = panel.url {
                model.install(archive: archive)
            }
        }
    }

    private func exportReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Bao-cao-SciRIC.txt"
        let report = model.supportReport
        panel.begin { result in
            guard result == .OK, let url = panel.url else { return }
            do {
                try report.write(to: url, atomically: true, encoding: .utf8)
                model.showReport = false
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}
