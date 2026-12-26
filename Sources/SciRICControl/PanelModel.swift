import AppKit
import CryptoKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

@MainActor
final class PanelModel: ObservableObject {
    enum Setup: Int, CaseIterable {
        case machine = 1, core, connect, done

        func title(in language: PanelLanguage) -> String {
            let key = switch self {
            case .machine: "setup.step.machine"
            case .core: "setup.step.core"
            case .connect: "setup.step.connect"
            case .done: "setup.step.done"
            }
            return language.text(key)
        }
    }

    @Published private(set) var profiles: [CoreProfile]
    @Published private(set) var profileIndex = 0
    @Published private(set) var snapshot: CoreSnapshot?
    @Published private(set) var panelUpdate: CorePanelUpdate?
    @Published private(set) var busy = false
    @Published private var operationKey = ""
    @Published private var installProgress: CoreInstallProgress?
    private(set) var operation: String {
        get {
            switch installProgress {
            case .verifyArchive: language.text("setup.stage.verify")
            case .checkTools: language.text("setup.stage.tools")
            case .repair: language.text("setup.progress.repair")
            case .register: language.text("setup.stage.register")
            case .verifyInstallation: language.text("setup.stage.readback")
            case let .runtime(.download(name, version, bytes)):
                language.text("setup.progress.download", name, version,
                              bytes.formatted(.byteCount(style: .file).locale(language.locale)))
            case let .runtime(.verify(name)): language.text("setup.progress.runtimeVerify", name)
            case nil: language.text(operationKey)
            }
        }
        set { operationKey = newValue }
    }
    @Published private var statusKey: String?
    private(set) var status: String? {
        get { statusKey.map { language.text($0) } }
        set { statusKey = newValue }
    }
    @Published private var failureKey: String?
    private(set) var failure: String? {
        get { failureKey.map { language.text($0) } }
        set { failureKey = newValue }
    }
    @Published private(set) var targets: [CEETarget] = []
    @Published private(set) var targetDetails: CEETargetDetails?
    @Published private(set) var ceeVersionHistory: CEEVersionHistory?
    @Published private(set) var ceeHistoryVersions: [String] = []
    @Published private(set) var ceeHistoryVersion = ""
    @Published private(set) var lessonPreview: CEELessonPreview?
    @Published private(set) var lessonTarget: CEETarget?
    @Published private(set) var lessonTopics: [CEENativeTopic] = []
    @Published private(set) var retrospective: CEERetrospectiveCheckpoint?
    @Published private(set) var retrospectiveProgress: CEERetrospectiveProgress?
    @Published private(set) var retrospectiveAssessment: CoreCEEAssessmentResult?
    @Published var retrospectiveFull = false
    @Published private(set) var ceeRollbackPlan: CEERollback?
    @Published var lessonThread = ""
    @Published var setup: Setup = .machine
    @Published var onboarding = false
    @Published var section: PanelSection? = .overview
    @Published var focusedModule: String?
    @Published var confirmation: ControlPanel.Confirmation?
    @Published var selectedProject: String?
    @Published var selectedTarget: String?
    @Published var showReport = false
    @Published private(set) var canCancel = false
    @Published private(set) var installStage: CoreInstallStage?
    @Published private(set) var croPolicy: CROWorkflowPolicy?
    @Published private(set) var executionOptions: CoreExecutionOptions?
    @Published private(set) var croUsage: CoreCROUsage?
    @Published private(set) var codexAccountUsage: CoreCodexAccountUsage?
    @Published private(set) var accountUsageRead = false
    @Published private(set) var croUsageQuery: CROUsageQuery?
    @Published var croUsageDays = 7
    @Published var croUsageProject = ""
    @Published var croUsageSession = ""
    @Published private(set) var backends: [CoreNativeBackend] = []
    @Published private(set) var builderRequest: BuilderRequest?
    @Published private(set) var builderHostReceipt: CoreBuilderHostReceipt?
    private var builderHost: CoreBuilderHost?
    private var builderWatch: Task<Void, Never>?
    @Published var builderKind: BuilderKind?
    @Published var builderWorkspace: URL?
    @Published var builderGoal = ""
    @Published private(set) var issueNotifications: Bool
    @Published var language: PanelLanguage {
        didSet { preferences.set(language.rawValue, forKey: PanelLanguage.preference) }
    }
    @Published private(set) var notificationsBlocked = false
    @Published private(set) var requestingNotificationPermission = false
    private var task: Task<Void, Never>?
    private var lessonRequest: UUID?
    private var retrospectiveRequest: UUID?
    private var ceeHistoryRequest: UUID?

    private var controller: CoreController?
    private var retry: (() -> Void)?
    private let resources: URL
    private let preferences: UserDefaults
    private var notifiedOfIssue = false
    private static let notificationPreference = "panel.issueNotifications"
    private static let issueNotificationID = "org.sciric.control-panel.core-attention"

    struct CROUsageQuery: Equatable {
        let days: Int
        let project: String
        let session: String
    }

    init(profiles: [CoreProfile] = CoreProfile.detect(),
         resources: URL = Bundle.main.resourceURL ?? Bundle.main.bundleURL,
         preferences: UserDefaults = .standard) {
        self.resources = resources
        self.preferences = preferences
        let language = PanelLanguage.initial(preferences: preferences, domain: Bundle.main.bundleIdentifier)
        self.language = language
        preferences.set(language.rawValue, forKey: PanelLanguage.preference)
        self.issueNotifications = preferences.bool(forKey: Self.notificationPreference)
        self.profiles = profiles
        if let profile = profiles.first {
            controller = CoreController(profile: profile, resources: resources)
        }
    }

    var profile: CoreProfile? { profiles.indices.contains(profileIndex) ? profiles[profileIndex] : nil }

    func selectProfile(_ index: Int) {
        guard profiles.indices.contains(index), index != profileIndex, !busy else { return }
        profileIndex = index
        controller = CoreController(profile: profiles[index], resources: resources)
        targets = []
        backends = []
        croPolicy = nil
        executionOptions = nil
        croUsage = nil
        codexAccountUsage = nil
        accountUsageRead = false
        croUsageQuery = nil
        croUsageProject = ""
        croUsageSession = ""
        builderRequest = nil
        builderHostReceipt = nil
        notifiedOfIssue = false
        if issueNotifications { clearIssueNotification(in: .current()) }
        selectedProject = nil
        selectedTarget = nil
        focusedModule = nil
        clearTargetDetails()
        closeCEELessons()
        ceeRollbackPlan = nil
        snapshot = nil
        status = nil
        setup = .machine
        onboarding = false
        refresh()
    }

    private func begin(_ title: String, _ operation: @escaping @MainActor (CoreController) async throws -> Void) {
        guard !busy else { return }
        guard let controller else {
            failure = "message.profile.none"
            return
        }
        busy = true
        self.operation = title
        failure = nil
        retry = { [weak self] in self?.begin(title, operation) }
        task = Task { [self] in
            defer {
                self.canCancel = false
                self.installStage = nil
                self.installProgress = nil
                self.task = nil
                self.busy = false
                self.operation = ""
            }
            do {
                try await operation(controller)
                self.retry = nil
            } catch is CancellationError {
                self.snapshot = try? await controller.snapshot()
                self.status = "message.canceled"
            } catch {
                self.failure = Self.safeError(error)
                if case CoreFailure.staleCROPolicy = error {
                    self.retry = { [weak self] in self?.readCROPolicy() }
                }
                if let latest = try? await controller.snapshot() {
                    self.snapshot = latest
                }
            }
            await self.syncIssueNotification()
        }
    }

    func retryOperation() { retry?() }

    func dismissFailure() { failure = nil }
    func dismissStatus() { status = nil }

    func resumeSetup() {
        setup = .machine
        onboarding = true
        refresh()
    }

    var codexStatus: (text: String, positive: Bool) {
        let total = snapshot?.groups.reduce(0) { $0 + $1.capabilityCount } ?? 0
        if total > 0, !backends.isEmpty {
            let results = backends.map { backend in
                let counts = backend.enabledEntries.map { "\($0)/\(total)" } ?? language.text("usage.unknown")
                let duplicates = backend.duplicateEntries ?? 0
                return "\(backend.name) \(counts)" + (duplicates > 0 ? language.text("diagnostics.duplicates", Int64(duplicates)) : "")
            }
            let allFound = backends.allSatisfy {
                $0.enabledEntries == total && $0.duplicateEntries == 0
            }
            return (results.joined(separator: " · "), allFound)
        }
        if profile?.codexApplication == nil { return (language.text("codex.notFound"), false) }
        return (language.text("codex.found"), false)
    }

    func refresh() {
        begin("operation.check") { [weak self] service in
            let state = try await service.snapshot()
            let backends = state.phase == .installed ? await service.nativeBackends() : []
            self?.snapshot = state
            self?.backends = backends
            if state.phase == .installed {
                await self?.restoreBuilderSelection(service)
            }
        }
    }

    private var builderSelectionKey: String? {
        guard let profile else { return nil }
        let scope = SHA256.hash(data: Data((profile.statePath + "\0" + profile.codexHomePath).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return "panel.builder.selection." + scope
    }

    private func rememberBuilder(_ request: BuilderRequest) {
        builderRequest = request
        if let key = builderSelectionKey {
            preferences.set(request.file.path, forKey: key)
        }
    }

    private func restoreBuilderSelection(_ service: CoreController) async {
        guard builderRequest == nil, let key = builderSelectionKey,
              let path = preferences.string(forKey: key) else { return }
        guard let request = try? await service.readBuilderRequest(URL(filePath: path)) else { return }
        builderRequest = request
        builderHostReceipt = try? await service.reconcileBuilder(request)
    }

    func inspectPanelUpdate(_ file: URL) {
        begin("operation.checkDMG") { [weak self] _ in
            self?.panelUpdate = nil
            let candidate = try await Task.detached(priority: .utility) { try CorePanelUpdate.inspect(file) }.value
            self?.panelUpdate = candidate
        }
    }

    func revealPanelUpdate() {
        guard let candidate = panelUpdate else { return }
        begin("operation.checkDigest") { [weak self] _ in
            self?.panelUpdate = nil
            try await Task.detached(priority: .utility) { try candidate.verifyUnchanged() }.value
            self?.panelUpdate = candidate
            self?.showLocalItem(candidate.archive)
        }
    }

    func setIssueNotifications(_ enabled: Bool) {
        guard !requestingNotificationPermission else { return }
        issueNotifications = enabled
        preferences.set(enabled, forKey: Self.notificationPreference)
        if !enabled {
            notificationsBlocked = false
            notifiedOfIssue = false
            clearIssueNotification(in: .current())
            return
        }
        requestingNotificationPermission = true
        Task {
            defer { self.requestingNotificationPermission = false }
            let center = UNUserNotificationCenter.current()
            do {
                if await center.notificationSettings().authorizationStatus == .notDetermined {
                    _ = try await center.requestAuthorization(options: [.alert])
                }
                self.notificationsBlocked = !(await self.alertsAllowed(in: center))
            } catch {
                self.notificationsBlocked = true
                self.failure = "message.notification.error"
            }
        }
    }

    private func syncIssueNotification() async {
        guard issueNotifications else { return }
        let center = UNUserNotificationCenter.current()
        let allowed = await alertsAllowed(in: center)
        guard issueNotifications else { return }
        notificationsBlocked = !allowed
        guard snapshot?.needsAttention == true else {
            notifiedOfIssue = false
            clearIssueNotification(in: center)
            return
        }
        guard allowed, !NSApp.isActive, !notifiedOfIssue else { return }
        let delivered = await center.deliveredNotifications()
        guard issueNotifications, snapshot?.needsAttention == true, !NSApp.isActive,
              !delivered.contains(where: { $0.request.identifier == Self.issueNotificationID })
        else { return }
        let content = UNMutableNotificationContent()
        content.title = language.text("notification.title")
        content.body = language.text("notification.body")
        notifiedOfIssue = true
        do {
            try await center.add(UNNotificationRequest(identifier: Self.issueNotificationID,
                                                       content: content, trigger: nil))
            if !issueNotifications { clearIssueNotification(in: center) }
        } catch {
            notifiedOfIssue = false
        }
    }

    private func alertsAllowed(in center: UNUserNotificationCenter) async -> Bool {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus == .authorized && settings.alertSetting == .enabled
    }

    private func clearIssueNotification(in center: UNUserNotificationCenter) {
        center.removePendingNotificationRequests(withIdentifiers: [Self.issueNotificationID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.issueNotificationID])
    }

    func install(archive: URL? = nil, setupFlow: Bool = false) {
        begin("operation.install") { [weak self] service in
            guard let model = self else { return }
            model.canCancel = true
            model.installStage = .verifyArchive
            let state = try await service.install(archive: archive) { [weak model] progress in
                Task { @MainActor [weak model] in
                    let stage = progress.stage
                    guard let model, model.busy, let previous = model.installStage,
                          previous.rawValue <= stage.rawValue else { return }
                    model.installStage = stage
                    model.installProgress = progress
                    if stage.rawValue >= CoreInstallStage.register.rawValue { model.canCancel = false }
                }
            }
            model.snapshot = state
            model.backends = await service.nativeBackends()
            if setupFlow { model.setup = .connect }
            model.status = "message.installed"
        }
    }

    func cancelPreparation() {
        guard canCancel else { return }
        canCancel = false
        task?.cancel()
    }

    func installGit() {
        begin("operation.appleInstaller") { [weak self] _ in
            try await Task.detached(priority: .utility) { try RuntimeProvisioner.requestGitToolsInstall() }.value
            self?.status = "message.appleInstaller"
        }
    }

    func linkRuntime(_ enabled: Bool) {
        begin("operation.runtime.link") { [weak self] service in
            self?.snapshot = try await service.setRuntimePathLinked(enabled)
            self?.status = "message.runtime.link"
        }
    }

    var hasHomebrew: Bool {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].contains {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    func installPoppler() {
        guard hasHomebrew else {
            openURL(RuntimeProvisioner.homebrewInstallerURL.absoluteString)
            return
        }
        guard let profile else { return }
        begin("operation.poppler") { [weak self] service in
            let runtime = RuntimeProvisioner(profileState: profile.state)
            let environment = ["HOME": profile.homePath]
            try await runtime.installPoppler(environment: environment)
            self?.snapshot = try await service.snapshot()
            self?.status = "message.poppler"
        }
    }

    func setGroup(_ id: String, enabled: Bool) {
        begin("operation.routing") { [weak self] service in
            self?.snapshot = try await service.setGroup(id, enabled: enabled)
            self?.backends = await service.nativeBackends()
            if id == "cro" {
                self?.croPolicy = enabled ? try await service.croWorkflowPolicy() : nil
            }
            self?.status = "message.routing"
        }
    }

    func rollback() {
        begin("operation.rollback") { [weak self] service in
            self?.snapshot = try await service.rollback()
            self?.backends = await service.nativeBackends()
            self?.status = "message.rollback"
        }
    }

    func backupRouting() {
        begin("operation.backup") { [weak self] service in
            self?.snapshot = try await service.backupRouting()
            self?.status = "message.backup"
        }
    }

    func restore() {
        begin("operation.restore") { [weak self] service in
            self?.snapshot = try await service.restoreBackup()
            self?.backends = await service.nativeBackends()
            self?.status = "message.restore"
        }
    }

    func uninstall() {
        begin("operation.uninstall") { [weak self] service in
            self?.snapshot = try await service.uninstall()
            self?.backends = []
            self?.croPolicy = nil
            self?.builderRequest = nil
            self?.targets = []
            self?.clearTargetDetails()
            self?.status = "message.uninstall"
        }
    }

    func readCROPolicy() {
        begin("operation.cro.read") { [weak self] service in
            self?.croPolicy = nil
            self?.croPolicy = try await service.croWorkflowPolicy()
        }
    }

    func readExecutionOptions() {
        begin("execution.loading") { [weak self] service in
            self?.executionOptions = nil
            self?.executionOptions = try await service.executionOptions()
        }
    }

    func updateExecutionPreference(_ requested: CoreExecutionPolicy) {
        guard let previous = executionOptions?.preference else { return }
        begin("execution.saving") { [weak self] service in
            self?.executionOptions = try await service.saveExecutionPreference(requested, replacing: previous)
        }
    }

    var currentCROUsageQuery: CROUsageQuery {
        CROUsageQuery(days: croUsageDays, project: croUsageProject, session: croUsageSession)
    }

    func readCROUsage() {
        let query = currentCROUsageQuery
        begin("usage.loading") { [weak self] service in
            let usage = try await service.croUsage(days: query.days, project: query.project, session: query.session)
            self?.croUsageQuery = query
            self?.croUsage = usage
        }
    }

    func readCodexAccountUsage() {
        begin("usage.account.loading") { [weak self] service in
            self?.codexAccountUsage = nil
            self?.accountUsageRead = false
            let usage = try await service.codexAccountUsage()
            self?.codexAccountUsage = usage
            self?.accountUsageRead = true
        }
    }

    func updateCROPolicy(_ mode: CROWorkflowMode) {
        guard let expected = croPolicy else { return }
        begin("operation.cro.mode") { [weak self] service in
            self?.croPolicy = nil
            self?.croPolicy = try await service.setCROWorkflowMode(mode, expected: expected)
            self?.status = "message.cro.mode"
        }
    }

    func updateCROCeiling(_ level: CROEffortCeiling) {
        guard let expected = croPolicy else { return }
        begin("operation.cro.ceiling") { [weak self] service in
            self?.croPolicy = nil
            self?.croPolicy = try await service.setCROEffortCeiling(level, expected: expected)
            self?.status = "message.cro.ceiling"
        }
    }

    func probeNative() {
        begin("operation.backends") { [weak self] service in
            self?.backends = await service.nativeBackends()
            self?.status = "message.backends"
        }
    }

    var hookStatus: String {
        let tracked = backends.compactMap(\.trustedHooks)
        let pending = backends.compactMap(\.reviewHooks)
        guard !tracked.isEmpty else { return snapshot?.hookTrust ?? language.text("usage.unknown") }
        let trusted = tracked.max() ?? 0
        let review = pending.max() ?? 0
        if trusted + review == 0 {
            return language.text("message.noHooks")
        }
        return language.text("diagnostics.hook.summary", Int64(trusted), Int64(review))
    }

    func prepareBuilder() {
        guard let kind = builderKind, let workspace = builderWorkspace else { return }
        let goal = builderGoal
        begin("operation.builder.prepare") { [weak self] service in
            let request = try await service.prepareBuilder(kind, workspace: workspace, goal: goal)
            self?.rememberBuilder(request)
            self?.builderKind = nil
            self?.builderGoal = ""
            self?.builderWorkspace = nil
            self?.status = "message.builder.prepared"
        }
    }

    func runBuilder() {
        guard let kind = builderKind, let workspace = builderWorkspace, let profile,
              builderHost == nil else { return }
        let goal = builderGoal
        begin("builder.starting") { [weak self] service in
            guard let self else { return }
            let request = try await service.prepareBuilder(kind, workspace: workspace, goal: goal)
            self.rememberBuilder(request)
            self.builderHostReceipt = nil
            self.builderKind = nil
            self.builderGoal = ""
            self.builderWorkspace = nil
            try await self.startBuilder(request, profile: profile, service: service)
        }
    }

    func runPreparedBuilder() {
        guard let request = builderRequest, request.status == .prepared, let profile,
              builderHost == nil, builderHostReceipt == nil else { return }
        begin("builder.starting") { [weak self] service in
            try await self?.startBuilder(request, profile: profile, service: service)
        }
    }

    var builderCanResume: Bool {
        guard builderHost == nil, let request = builderRequest else { return false }
        return builderHostReceipt?.canResume(request.status) == true
    }

    func resumeBuilder() {
        guard builderCanResume, let request = builderRequest, let profile else { return }
        begin("builder.starting") { [weak self] service in
            try await self?.startBuilder(request, profile: profile, service: service, resuming: true)
        }
    }

    private func startBuilder(_ request: BuilderRequest, profile: CoreProfile, service: CoreController,
                              resuming: Bool = false) async throws {
        do {
            let launch = try await service.builderLaunch(request, resuming: resuming)
            let verified = launch.request
            let host = CoreBuilderHost(request: verified, receiptPath: launch.receiptPath)
            builderHostReceipt = try await host.start(launch, resuming: resuming)
            builderHost = host
            watchBuilder(host, request: verified, profile: profile, service: service)
        } catch {
            builderHostReceipt = try? await service.reconcileBuilder(request)
            retry = nil
            throw error
        }
    }

    private func watchBuilder(_ host: CoreBuilderHost, request: BuilderRequest, profile: CoreProfile,
                              service: CoreController) {
        builderWatch = Task { [weak self] in
            defer {
                self?.builderHost = nil
                self?.builderWatch = nil
            }
            do {
                while let receipt = try await host.poll() {
                    if self?.profile == profile, self?.builderRequest?.file == request.file {
                        self?.builderHostReceipt = receipt
                    }
                    guard receipt.status == .running else { break }
                    try await Task.sleep(for: .milliseconds(250))
                }
                if self?.profile == profile, self?.builderRequest?.file == request.file {
                    self?.builderRequest = try await service.readBuilderRequest(request.file)
                }
            } catch {
                if self?.profile == profile { self?.failure = Self.safeError(error) }
            }
        }
    }

    func interruptBuilder() {
        guard let builderHost, builderHostReceipt?.status == .running else { return }
        Task {
            do { try await builderHost.interrupt() }
            catch { failure = Self.safeError(error) }
        }
    }

    var builderCanInterrupt: Bool { builderHost != nil && builderHostReceipt?.status == .running }

    func readBuilderRequest(_ file: URL) {
        begin("operation.builder.read") { [weak self] service in
            self?.builderRequest = nil
            self?.builderHostReceipt = nil
            let request = try await service.readBuilderRequest(file)
            self?.rememberBuilder(request)
            self?.builderHostReceipt = try await service.reconcileBuilder(request)
        }
    }

    func copyBuilderPrompt() {
        guard let file = builderRequest?.file, let profile else { return }
        begin("operation.builder.copy") { [weak self] service in
            self?.builderRequest = nil
            let request = try await service.readBuilderRequest(file)
            try await service.verifyManualBuilderHandoff(request)
            self?.builderRequest = request
            self?.copyBuilderPrompt(request, profile: profile)
        }
    }

    private func copyBuilderPrompt(_ request: BuilderRequest, profile: CoreProfile) {
        let action: String
        switch request.status {
        case .prepared: action = "Tiếp nhận TaskRequest đã lưu"
        case .pending: action = "Đối chiếu lượt thực thi đang chờ của TaskRequest"
        case .blocked, .failed: action = "Xem checkpoint và tiếp tục TaskRequest"
        case .completed, .changed, .previousRelease: return
        }
        let prompt = """
        Dùng $sciric trong chủ đề nguồn đang mở để \(action) tại tệp sau:
        \(request.file.path)
        Đối chiếu SHA-256 \(request.sha256) với tệp ngay trước khi giao cho SciRIC.
        Kiểm tra phiên Codex hiện tại có đúng hồ sơ và đang mở đúng thư mục chứa tệp. Dừng nếu khác.
        Dùng launcher \(profile.state.appending(path: "bin/sciric").path), truyền nguyên văn hai đường dẫn sau cho mọi lệnh SciRIC:
        SCIRIC_STATE: \(profile.statePath)
        CODEX_HOME: \(profile.codexHomePath)
        Giữ nguyên TaskRequest và lưu kết quả, bằng chứng kiểm thử và phản biện vào TaskResult của chính yêu cầu.
        """
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(prompt, forType: .string) {
            status = "message.builder.copied"
        } else {
            failure = "message.builder.copyError"
        }
    }

    func readTargets() {
        begin("operation.cee.targets") { [weak self] service in
            let observed = try await service.ceeTargets()
            guard let self else { return }
            self.targets = observed
            self.clearTargetDetails()
            if !observed.contains(where: { $0.id == self.selectedTarget && $0.project == self.selectedProject }) {
                self.selectedTarget = nil
            }
        }
    }

    func readTarget(_ target: CEETarget) {
        guard selectedProject == target.project, selectedTarget == target.id else { return }
        targetDetails = nil
        begin("operation.cee.target") { [weak self] service in
            let details = try await service.ceeTargetDetails(target.id, project: target.project)
            if self?.selectedProject == target.project, self?.selectedTarget == target.id {
                self?.targetDetails = details
            }
        }
    }

    func changeTarget(_ target: CEETarget, to mode: CEEMode) {
        guard selectedProject == target.project, selectedTarget == target.id else { return }
        begin("operation.cee.mode") { [weak self] service in
            self?.targets = try await service.setCEEMode(target: target.id, project: target.project, mode: mode)
            self?.clearTargetDetails()
        }
    }

    func readCEEVersionHistory(_ target: CEETarget, version: String) {
        guard !busy, selectedProject == target.project, selectedTarget == target.id else { return }
        let request = UUID()
        ceeHistoryRequest = request
        ceeVersionHistory = nil
        ceeHistoryVersion = version
        begin("cee.versions.read") { [weak self] service in
            let history = try await service.ceeVersionHistory(target.id, project: target.project, version: version)
            guard let self, self.ceeHistoryRequest == request, self.selectedProject == target.project,
                  self.selectedTarget == target.id, NSApp.isActive else { return }
            if !history.canReadEntries || version.isEmpty {
                self.ceeHistoryVersions = history.versions
            }
            self.ceeVersionHistory = history
        }
    }

    func copyCEERetrospective(_ target: CEETarget) {
        guard selectedProject == target.project, selectedTarget == target.id else { return }
        begin("operation.cee.retro") { [weak self] service in
            let prompt = try await service.ceeRetrospectivePrompt(target.id, project: target.project)
            guard let self, self.selectedProject == target.project, self.selectedTarget == target.id else { return }
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(prompt, forType: .string) {
                self.status = "message.cee.retro.copied"
            } else {
                self.failure = "message.cee.retro.error"
            }
        }
    }

    func openCEELessons(_ target: CEETarget) {
        guard selectedTarget == target.id, selectedProject == target.project, !busy else { return }
        lessonThread = ""
        clearCEELessonPreview()
        lessonTarget = target
        dismissFailure()
    }

    func readCEELessons() {
        guard let target = lessonTarget, selectedTarget == target.id, selectedProject == target.project else { return }
        let thread = lessonThread.trimmingCharacters(in: .whitespacesAndNewlines)
        lessonPreview = nil
        let request = UUID()
        lessonRequest = request
        begin("operation.cee.lessons") { [weak self] service in
            let preview = try await service.ceeLessons(target.id, project: target.project, thread: thread)
            guard let self, self.lessonRequest == request, NSApp.isActive,
                  self.lessonTarget?.id == target.id, self.selectedProject == target.project,
                  self.lessonThread.trimmingCharacters(in: .whitespacesAndNewlines) == thread else { return }
            self.lessonPreview = preview
        }
    }

    func closeCEELessons() {
        clearCEELessonPreview()
        lessonTarget = nil
        lessonThread = ""
        lessonTopics = []
    }

    func readCEETopics() {
        guard let target = lessonTarget, selectedTarget == target.id, selectedProject == target.project else { return }
        begin("cee.topics.loading") { [weak self] service in
            let topics = try await service.ceeNativeTopics(target.id, project: target.project)
            guard let self, self.lessonTarget?.id == target.id, self.selectedProject == target.project else { return }
            self.lessonTopics = topics
        }
    }

    func readCEERetrospective() {
        updateCEERetrospective(start: false)
    }

    func startCEERetrospective() {
        updateCEERetrospective(start: true)
    }

    func assessCEERetrospective() {
        guard let target = lessonTarget, selectedTarget == target.id, selectedProject == target.project,
              let run = retrospectiveProgress?.run, let windows = retrospectiveProgress?.windows,
              retrospectiveProgress?.assessmentUnresolved != true,
              !busy else { return }
        let thread = lessonThread.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = UUID()
        retrospectiveRequest = request
        retrospectiveAssessment = nil
        begin("cee.retrospective.assessing") { [weak self] service in
            self?.retry = nil
            let result = try await service.assessCEERetrospective(target.id, project: target.project, thread: thread,
                                                                 run: run, windows: windows)
            let progress = try await service.ceeRetrospectiveProgress(target.id, project: target.project, thread: thread)
            guard let self, self.retrospectiveRequest == request, NSApp.isActive else { return }
            self.retrospective = nil
            self.retrospectiveProgress = progress
            self.retrospectiveAssessment = result
        }
    }

    private func updateCEERetrospective(start: Bool) {
        guard let target = lessonTarget, selectedTarget == target.id, selectedProject == target.project,
              !busy else { return }
        let selected = lessonThread.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty else { return }
        let request = UUID()
        let full = retrospectiveFull
        retrospectiveRequest = request
        retrospectiveProgress = nil
        retrospectiveAssessment = nil
        if start { retrospective = nil }
        begin(start ? "cee.retrospective.loading" : "cee.retrospective.read") { [weak self] service in
            if start {
                let checkpoint = try await service.beginCEERetrospective(target.id, project: target.project,
                                                                         thread: selected, full: full)
                guard self?.retrospectiveRequest == request else { return }
                self?.retrospective = checkpoint
            }
            let progress = try await service.ceeRetrospectiveProgress(target.id, project: target.project, thread: selected)
            guard let self, self.retrospectiveRequest == request, self.lessonTarget?.id == target.id,
                  self.selectedProject == target.project, NSApp.isActive else { return }
            self.retrospectiveProgress = progress
            if progress.state == .pending || progress.state == .otherScope || progress.state == .unavailable {
                self.retrospectiveFull = false
            }
        }
    }

    func planCEERollback(_ target: CEETarget, candidate: String) {
        guard selectedTarget == target.id, selectedProject == target.project else { return }
        begin("operation.cee.rollback.plan") { [weak self] service in
            let plan = try await service.planCEERollback(target, candidate: candidate)
            guard let self, self.selectedTarget == target.id, self.selectedProject == target.project else { return }
            self.ceeRollbackPlan = plan
        }
    }

    func dismissCEERollback() { ceeRollbackPlan = nil }

    func copyCEERollback() {
        guard let plan = ceeRollbackPlan, selectedTarget == plan.target, selectedProject == plan.project else { return }
        begin("operation.cee.rollback.verify") { [weak self] service in
            self?.ceeRollbackPlan = nil
            let prompt = try await service.ceeRollbackPrompt(plan)
            guard let self, self.selectedTarget == plan.target, self.selectedProject == plan.project else { return }
            NSPasteboard.general.clearContents()
            if NSPasteboard.general.setString(prompt, forType: .string) {
                self.status = "message.cee.rollback.copied"
            } else {
                self.failure = "message.cee.rollback.error"
            }
        }
    }

    func clearCEELessonPreview() {
        lessonRequest = nil
        lessonPreview = nil
        retrospective = nil
        retrospectiveRequest = nil
        retrospectiveProgress = nil
        retrospectiveAssessment = nil
        retrospectiveFull = false
    }

    func clearCEEVersionHistory() {
        ceeHistoryRequest = nil
        ceeVersionHistory = nil
        ceeHistoryVersion = ""
        ceeHistoryVersions = []
    }

    func clearTargetDetails() {
        targetDetails = nil
        clearCEEVersionHistory()
    }

    var codexOpenTitle: String {
        guard let profile, profile.codexApplication != nil else { return language.text("codex.setup") }
        return profile.usesDefaultDesktopProfile ? language.text("codex.open") : language.text("codex.open.help")
    }

    func openCodex() {
        guard let profile else { return }
        if let app = profile.codexApplication {
            guard profile.usesDefaultDesktopProfile else {
                failure = nil
                status = "message.codex.profile"
                return
            }
            NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, error in
                if error != nil {
                    Task { @MainActor in self.failure = "message.codex.openError" }
                }
            }
        } else {
            openURL(RuntimeProvisioner.codexURL.absoluteString)
        }
    }

    func openURL(_ value: String) {
        guard let url = URL(string: value), ["https", "x-apple.systempreferences"].contains(url.scheme ?? "") else { return }
        if !NSWorkspace.shared.open(url) {
            failure = "message.url"
        }
    }

    func showLocalItem(_ url: URL?) {
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            failure = "message.location"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openQuickStart() {
        let guide = resources.appending(path: language.effective().rawValue + ".lproj/QuickStart.md")
        guard FileManager.default.isReadableFile(atPath: guide.path), NSWorkspace.shared.open(guide) else {
            failure = "message.location"
            return
        }
    }

    var supportReport: String {
        let title = "SciRIC Control Panel \(CoreController.panelVersion)"
        guard let snapshot else { return title + "\n" + language.text("report.empty") }
        var lines = [
            title,
            "Core \(snapshot.version ?? language.text("usage.unknown"))",
            language.text("report.status", snapshot.phase.label(in: language)),
            language.text("report.hooks", hookStatus),
            language.text("report.tools.required", snapshot.missingRequired.joined(separator: ", ")),
            language.text("report.tools.optional", snapshot.missingOptional.joined(separator: ", "))
        ]
        for group in snapshot.groups {
            lines.append(language.text("report.group", group.title, Int64(group.installedCount),
                                       Int64(group.enabledCount), Int64(group.readyCount)))
        }
        for diagnostic in snapshot.externalCollectors {
            let title = language.text("diagnostics.collector", diagnostic.collector.rawValue.uppercased())
            lines.append(title + " · " + language.text("diagnostics.collector." + diagnostic.status.rawValue))
        }
        for backend in backends {
            lines.append(language.text("report.backend", backend.name,
                                       backend.enabledEntries.map(String.init) ?? language.text("usage.unknown"),
                                       backend.duplicateEntries.map(String.init) ?? language.text("usage.unknown")))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func safeError(_ error: Error) -> String {
        if let failure = error as? CoreFailure {
            switch failure {
            case .busy: return "error.core.busy"
            case .nativeThreadBusy: return "builder.error.nativeBusy"
            case .builderAccount: return "builder.error.account"
            case .ceeAssessmentHost: return "cee.retrospective.error.host"
            case .builderScope: return "builder.error.scope"
            case .unavailable: return "error.core.unavailable"
            case .badCatalog: return "error.core.catalog"
            case .unknownRelease: return "error.core.release"
            case .badPackage: return "error.core.package"
            case .missingTools: return "error.core.tools"
            case .lowDisk: return "error.core.disk"
            case .unsupportedTarget: return "error.core.permission"
            case .staleCROPolicy: return "error.execution.stale"
            case .inconsistentState: return "error.core.state"
            case .command: return "error.generic.help"
            case .timeout: return "error.core.timeout"
            case .noBackup, .noRoutingBackup: return "error.core.backup"
            case .recoveryFailed: return "error.core.recovery"
            }
        }
        if let failure = error as? CoreExecutionPolicy.Failure {
            switch failure {
            case .host: return "error.execution.host"
            case .conflict: return "error.execution.conflict"
            case .stale: return "error.execution.stale"
            }
        }
        let value = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let lines = value.split(whereSeparator: \.isNewline)
        let safe = lines.prefix(2).joined(separator: " ")
        if safe.count > 300 || safe.contains("/Users/") || safe.contains("/private/") ||
            safe.localizedCaseInsensitiveContains("authorization") || safe.localizedCaseInsensitiveContains("token") {
            return "error.generic.help"
        }
        return safe.isEmpty ? "error.generic" : safe
    }
}

extension CorePhase {
    func label(in language: PanelLanguage) -> String {
        switch self {
        case .missing: language.text("phase.missing")
        case .installed: language.text("phase.installed")
        case .interrupted: language.text("phase.interrupted")
        case .broken: language.text("phase.broken")
        }
    }
}

extension CEEMode {
    func label(in language: PanelLanguage) -> String {
        switch self {
        case .off: language.text("mode.off")
        case .observe: language.text("mode.observe")
        case .evolve: language.text("mode.evolve")
        }
    }
}


extension CROWorkflowMode {
    func label(in language: PanelLanguage) -> String {
        switch self {
        case .observe: language.text("mode.observe")
        case .advisory: language.text("mode.advisory")
        case .active: language.text("mode.active")
        }
    }
}
