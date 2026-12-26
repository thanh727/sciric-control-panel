import CryptoKit
import Darwin
import Foundation

struct CoreProfile: Equatable, Identifiable, Sendable {
    let label: String
    let home: URL
    let codexHome: URL
    let state: URL

    var id: String { state.path }
    var homePath: String { CoreIO.nativeDirectoryPath(home) }
    var statePath: String { CoreIO.nativeDirectoryPath(state) }
    var codexHomePath: String {
        let selected = CoreIO.nativeDirectoryPath(codexHome)
        let file = state.appending(path: "native-home.json")
        if let binding = try? CoreIO.read(Binding.self, from: file), binding.home.hasPrefix("/"),
           CoreIO.nativeDirectoryPath(URL(filePath: binding.home)).utf8.elementsEqual(selected.utf8) {
            return binding.home
        }
        return selected
    }
    private static let desktopExecutable = "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"

    var codexApplication: URL? {
        [home.appending(path: "Applications"), URL(filePath: "/Applications")]
            .flatMap { directory in ["Codex.app", "ChatGPT.app"].map { directory.appending(path: $0) } }
            .first { FileManager.default.isExecutableFile(atPath: $0.appending(path: Self.desktopExecutable).path) }
    }

    var codexDesktopExecutable: URL? { codexApplication?.appending(path: Self.desktopExecutable) }

    var usesDefaultCodexHome: Bool {
        codexHome.resolvingSymlinksInPath().path == home.appending(path: ".codex").resolvingSymlinksInPath().path
    }

    var usesDefaultDesktopProfile: Bool {
        state.resolvingSymlinksInPath() == home.appending(path: ".local/share/sciric-open-beta").resolvingSymlinksInPath()
            && usesDefaultCodexHome
    }

    static func detect() -> [Self] {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        let primary = home.appending(path: ".local/share/sciric-open-beta")
        let fallback = home.appending(path: ".codex-sciric-open-beta")
        var profiles = [Self(label: "profile.current", home: home, codexHome: fallback, state: primary)]
        let env = ProcessInfo.processInfo.environment
        if let configuredState = env["SCIRIC_PANEL_STATE"], configuredState.hasPrefix("/"),
           let configuredCodex = env["SCIRIC_PANEL_CODEX_HOME"], configuredCodex.hasPrefix("/") {
            let selected = URL(filePath: configuredState).resolvingSymlinksInPath()
            let host = URL(filePath: configuredCodex).resolvingSymlinksInPath()
            let privateState = home.appending(path: ".local/share/sciric").resolvingSymlinksInPath()
            let privateHost = home.appending(path: ".codex").resolvingSymlinksInPath()
            if selected != primary, selected != privateState, host != privateHost {
                profiles.append(Self(label: "profile.configured", home: home, codexHome: host, state: selected))
            }
        }
        return profiles
    }

    private struct Binding: Decodable { let home: String }
}

enum CorePhase: String, Sendable {
    case missing, installed, interrupted, broken
}

enum CoreInstallStage: Int, CaseIterable, Sendable {
    case verifyArchive, prepareTools, register, verifyInstallation

    var title: String {
        switch self {
        case .verifyArchive: "Xác minh gói Free Core"
        case .prepareTools: "Chuẩn bị công cụ"
        case .register: "Đăng ký năm mô-đun"
        case .verifyInstallation: "Kiểm tra 26 năng lực"
        }
    }
}

enum CoreInstallProgress: Sendable {
    case verifyArchive, checkTools, repair, register, verifyInstallation
    case runtime(RuntimeProvisioner.Progress)

    var stage: CoreInstallStage {
        switch self {
        case .verifyArchive: .verifyArchive
        case .checkTools, .runtime: .prepareTools
        case .repair, .register: .register
        case .verifyInstallation: .verifyInstallation
        }
    }
}

struct CoreCapability: Decodable, Identifiable, Sendable {
    let module: String
    let capability: String
    let entrypoint: String
    let version: String
    var id: String { "\(module)/\(capability)" }
}

struct CoreModuleState: Identifiable, Sendable {
    let id: String
    let version: String
    let enabled: Bool
    let native: String
    let source: String?
    let capabilities: [CoreCapability]
    let dependencies: [String]
    let needsPresentationTools: Set<String>
    var isInstalled: Bool { native == "ready" || source != nil }
    var readyCount: Int {
        guard enabled, native == "ready" else { return 0 }
        return capabilities.count - needsPresentationTools.count
    }
}

struct CoreGroupState: Identifiable, Sendable {
    let id: String
    let title: String
    let modules: [CoreModuleState]
    var capabilityCount: Int { modules.reduce(0) { $0 + $1.capabilities.count } }
    var installedCount: Int { count { $0.isInstalled } }
    var enabledCount: Int { count { $0.isInstalled && $0.enabled } }
    var disabledCount: Int { count { !$0.enabled } }
    var readyCount: Int { modules.reduce(0) { $0 + $1.readyCount } }
    var needsAttentionCount: Int { capabilityCount - disabledCount - readyCount }
    var isEnabled: Bool { !modules.isEmpty && modules.allSatisfy(\.enabled) }

    private func count(where included: (CoreModuleState) -> Bool) -> Int {
        modules.filter(included).reduce(0) { $0 + $1.capabilities.count }
    }
}

struct CoreSnapshot: Sendable {
    let phase: CorePhase
    let version: String?
    let activeHash: String?
    let previousHash: String?
    let groups: [CoreGroupState]
    let missingRequired: [String]
    let missingOptional: [String]
    let runtimeDownloadBytes: Int
    let sebEnabled: Bool?
    let lifecycle: String?
    let externalCollectors: [CoreCollectorDiagnostic]
    let hookTrust: String?
    let backup: URL?
    let canRestoreRouting: Bool
    let native: [String: String]
    let dependencyState: Bool
    let moduleInventoryComplete: Bool
    let runtimePathLinked: Bool
    let portableRuntimeAvailable: Bool

    var groupsNeedingAttention: [CoreGroupState] {
        groups.filter { group in group.modules.contains { $0.enabled && $0.native != "ready" } }
    }

    var needsAttention: Bool {
        switch phase {
        case .missing: false
        case .broken, .interrupted: true
        case .installed:
            !missingRequired.isEmpty || !dependencyState || !moduleInventoryComplete || !groupsNeedingAttention.isEmpty
                || externalCollectors.contains(where: \.needsAttention)
        }
    }
}

enum CEEMode: String, CaseIterable, Codable, Sendable {
    case off, observe, evolve
}

struct CEETarget: Identifiable, Sendable {
    let id: String
    let project: String
    let mode: CEEMode
    let allowedModes: [CEEMode]
}

struct CEETargetDetails: Sendable {
    let target: CEETarget
    let history: [CEEHistoryEntry]
    let changes: [CEEChangeProgress]?
}

struct CEELessonPreview: Decodable, Sendable {
    struct Lesson: Decodable, Identifiable, Sendable {
        let id: String
        let revision: Int
        let guidance: String
    }

    let lessons: [Lesson]
    let more: Bool
}

struct CEENativeTopic: Decodable, Identifiable, Sendable {
    let id: String
    let updated: Int64
    let archived: Bool
}

struct CEERetrospectiveCheckpoint: Decodable, Sendable {
    let run: String?
    let mode: String?
    let status: String
}

struct CoreCEEAssessmentResult: Decodable, Sendable {
    let status: String
}

struct CEERetrospectiveProgress: Decodable, Sendable {
    enum State: String, Decodable, Sendable {
        case notStarted, unavailable, pending, complete, otherScope, abandoned
        case visibleComplete = "visible_complete"
        case noNewContext = "no_new_context"
    }

    enum Mode: String, Decodable, Sendable {
        case incremental, retrospective, visible
    }

    let state: State
    let mode: Mode?
    let run: String?
    let plannedTurns: Int?
    let assessmentUnresolved: Bool?
    let processedTurns: Int?
    let windows: Int?
    let windowIssued: Bool?
    let updated: String?
    let lastCompletedAt: String?
    let topicFindings: Int?
    let topicValidatedLinks: Int?
}

struct CEEHistoryEntry: Decodable, Sendable {
    struct Detail: Decodable, Sendable { let candidate: String? }
    let action: String
    let at: String
    let detail: Detail?
}

struct CEEVersionHistory: Decodable, Sendable {
    enum Availability: String, Decodable, Sendable {
        case ready, historyOnly, off, noGrant, accountUnverified
    }

    struct Entry: Decodable, Identifiable, Sendable {
        enum State: String, Decodable, Sendable {
            case proposed, planned, running, failed, candidate, activated, installed, rolledBack, ceeRolledBack
        }

        enum Basis: String, Decodable, Sendable {
            case controlled, observed
        }

        let id: String
        let state: State
        let basis: Basis
        let versionBefore: String
        let versionAfter: String
        let lesson: String
        let lessonRevision: Int
        let evidenceCount: Int
        let problem: String
        let change: String
        let at: String
        let manifest: String?
        let reviewed: Bool
        let baselineTests: Int?
        let candidateTests: Int?
        let lastReuse: String?
    }

    let availability: Availability
    let versions: [String]
    let entries: [Entry]
    let more: Bool

    var canReadEntries: Bool { availability == .ready || availability == .historyOnly }
}

struct CEERollback: Decodable, Sendable {
    let target: String
    let project: String
    let candidate: String
    let package: String
    let activeVersion: String
    let priorVersion: String
    let revision: String
}

struct CEEChangeProgress: Decodable, Identifiable, Sendable {
    let id: String
    let revision: Int
    let stage: String
    let updated: String
    let receipt: Receipt

    struct Receipt: Decodable, Sendable {
        let manifest: String?
        let candidate: String?
    }

    var reportsValidatedCandidate: Bool {
        ["candidate_validated", "awaiting_repository_policy", "awaiting_release_window"].contains(stage)
            && receipt.manifest?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
            && receipt.candidate?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }
}

enum CoreFailure: LocalizedError, Equatable {
    case busy
    case nativeThreadBusy
    case builderAccount
    case ceeAssessmentHost
    case builderScope
    case unavailable
    case badCatalog
    case unknownRelease
    case badPackage
    case missingTools([String])
    case lowDisk
    case unsupportedTarget
    case staleCROPolicy
    case inconsistentState
    case command(String)
    case timeout
    case noBackup
    case noRoutingBackup
    case recoveryFailed

    var errorDescription: String? {
        switch self {
        case .busy: "Đang có thao tác ghi được khóa. Hãy thử lại sau khi thao tác hoàn tất."
        case .nativeThreadBusy: "Một tiến trình Codex đang giữ quyền ghi chủ đề này."
        case .builderAccount: "Codex chưa xác nhận được tài khoản hoặc không gian làm việc của yêu cầu Builder."
        case .ceeAssessmentHost: "Chưa xác minh được phiên Codex cách ly cho CEE."
        case .builderScope: "Builder trực tiếp cần trạng thái Core và CEE được cấu hình riêng cho dự án."
        case .unavailable: "Chưa tìm thấy Core đang hoạt động. Hãy mở mục Cập nhật để cài hoặc sửa."
        case .badCatalog: "Không xác minh được danh mục 26 năng lực của Free Core."
        case .unknownRelease: "Chưa có nguồn tin cậy cho phiên bản Core này. Chọn lại ZIP Free Core đã xác minh."
        case .badPackage: "Gói ZIP không khớp SHA-256 của nguồn đã ghim."
        case .missingTools(let tools): "Thiếu công cụ: \(tools.joined(separator: ", "))."
        case .lowDisk: "Ổ lưu Core không đủ dung lượng cho Core và môi trường phụ thuộc."
        case .unsupportedTarget: "Mục tiêu chưa có quyền dùng chế độ này."
        case .staleCROPolicy: "Cấu hình CRO đã thay đổi. Đọc lại trước khi chỉnh sửa."
        case .inconsistentState: "Kết quả đọc lại khác trạng thái yêu cầu. Hãy chạy chẩn đoán hoặc sửa bản cài."
        case .command(let name): "Core không thực hiện được thao tác \(name). Kiểm tra quyền, tình trạng công cụ và thử lại."
        case .timeout: "Chờ quá lâu. Làm mới tình trạng trước khi thử lại."
        case .noBackup: "Không tìm thấy phiên bản khôi phục tương thích do Core quản lý."
        case .noRoutingBackup: "Không tìm thấy bản sao lựa chọn định tuyến tương thích của hồ sơ này."
        case .recoveryFailed: "Thao tác chưa hoàn tất và cần đối chiếu bản sao trước khi thử lại."
        }
    }
}

actor CoreController {
    static let panelVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.3"
    static let coreVersion = "0.1.9"
    static let coreSHA256 = PublicCoreRelease.sha256
    private static let previousCoreSHA256 = "3394296214c94ccf12938b0dcb35ca20614548c08a6958b4eaeced759f70fc63"
    static let archiveFilename = "SciRIC-Core-\(coreVersion).zip"
    static let estimatedDiskBytes: Int64 = 1_024 * 1_024 * 1_024

    let profile: CoreProfile
    let resources: URL
    let runtimePaths: [URL]
    private var changing = false

    init(profile: CoreProfile, resources: URL, runtimePaths: [URL] = []) {
        self.profile = profile
        self.resources = resources
        self.runtimePaths = runtimePaths
    }

    func nativeBackends() -> [CoreNativeBackend] {
        let paths = (commandEnvironment()["PATH"] ?? "").split(separator: ":")
            .map { URL(filePath: String($0), directoryHint: .isDirectory) }
        return CoreHostProbe.inspect(profile, resources: resources, path: paths)
    }

    func snapshot() throws -> CoreSnapshot {
        let inventory = try catalog()
        let environment = commandEnvironment()
        let pointer = try? currentPointer()
        let interrupted = FileManager.default.fileExists(atPath: profile.state.appending(path: "native-transition.json").path)
            || pointer?.pending != nil
        let probe = (pointer?.active == nil) ? nil : try? core(["doctor"], as: Doctor.self)
        let raw = probe == nil ? [] : (try? core(["modules"], as: [ModuleRecord].self)) ?? []
        let status = raw.reduce(into: [String: ModuleRecord]()) { $0[$1.id] = $1 }
        let phase: CorePhase
        if interrupted { phase = .interrupted }
        else if probe != nil { phase = .installed }
        else if pointer?.active != nil || pointer == nil { phase = .broken }
        else { phase = .missing }

        let providers = probe == nil ? [:] : nativeProviders()
        let receipt = pointer?.active.map { profile.state.appending(path: "dependency-receipts/\($0).json") }
        let publicTools = receipt.flatMap { try? CoreIO.read(DependencyReceipt.self, from: $0) }
        let dependencyState = publicTools.map {
            FileManager.default.isExecutableFile(atPath: $0.python)
                && FileManager.default.fileExists(atPath: $0.node_path)
        } ?? false
        let required = missingRequired(environment)
        let optional = missingOptional(environment)
        let groups = Self.groups.map { group in
            CoreGroupState(id: group.id, title: group.title, modules: group.modules.map { id in
                let capabilities = inventory.filter { $0.module == id }
                let item = status[id]
                let native = probe?.native[id] ?? item?.native ?? "unknown"
                let availability = readyStatus(for: id, native: native, tools: required,
                                               dependencies: dependencyState)
                let affected = id == "aps" && optional.contains(where: { $0 != "git" })
                    ? Set(capabilities.map(\.capability)).subtracting(["academic-storytelling", "scientific-asset-production"])
                    : []
                return CoreModuleState(id: id, version: item?.version ?? capabilities.first?.version ?? "",
                                       enabled: item?.enabled ?? probe.map { !$0.disabled.contains(id) } ?? false,
                                       native: availability,
                                       source: providers[id], capabilities: capabilities,
                                       dependencies: item?.dependencies ?? [], needsPresentationTools: affected)
            })
        }
        let lifecycle = probe == nil ? nil : try? core(["runtime", "lifecycle", "status"], as: Life.self)
        let link = RuntimeCodexPath(profile: profile)
        let backup = latestBackup()
        return CoreSnapshot(phase: phase, version: probe?.version, activeHash: pointer?.active,
                            previousHash: pointer?.previous, groups: groups, missingRequired: required,
                            missingOptional: optional,
                            runtimeDownloadBytes: RuntimeProvisioner.downloadBytes(missing: required),
                            sebEnabled: probe?.seb_client_enabled,
                            lifecycle: lifecycle?.summary, externalCollectors: CoreCollectorDiagnostic.inspect(home: profile.home),
                            hookTrust: nil, backup: backup?.url,
                            canRestoreRouting: phase == .installed && Self.supportsRoutingRestore(pointer?.active)
                                && backup?.routing != nil,
                            native: probe?.native ?? [:], dependencyState: dependencyState,
                            moduleInventoryComplete: raw.count == status.count
                                && Self.managedModules.isSubset(of: Set(status.keys)),
                            runtimePathLinked: link.isLinked(environment: environment),
                            portableRuntimeAvailable: link.hasPortablePaths)
    }

    func setGroup(_ id: String, enabled: Bool) throws -> CoreSnapshot {
        try mutating {
            guard let group = Self.groups.first(where: { $0.id == id }) else { throw CoreFailure.unavailable }
            try withRoutingLock {
                let members = Set(group.modules)
                try updateRouting(affected: members, disabled: enabled ? [] : members)
            }
            return try snapshot()
        }
    }

    func install(archive: URL? = nil, expectedHash: String? = nil,
                 progress: @escaping @Sendable (CoreInstallProgress) -> Void = { _ in }) async throws -> CoreSnapshot {
        guard !changing else { throw CoreFailure.busy }
        changing = true
        defer { changing = false }
        guard expectedHash == nil || expectedHash == Self.coreSHA256 else { throw CoreFailure.unknownRelease }
        let source = archive ?? resources.appending(path: Self.archiveFilename)
        let staging = try CoreIO.privateDirectory(in: FileManager.default.temporaryDirectory, prefix: "sciric-panel-install")
        defer { try? FileManager.default.removeItem(at: staging) }
        let captured = staging.appending(path: Self.archiveFilename)
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }

        progress(.verifyArchive)
        guard source.isFileURL,
              let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, (1...10_485_760).contains(size) else {
            throw CoreFailure.badPackage
        }
        try FileManager.default.copyItem(at: source, to: captured)
        guard try CoreIO.hash(captured) == Self.coreSHA256 else { throw CoreFailure.badPackage }
        let before = try currentPointer()
        try validateBinding()
        if let bytes = CoreIO.availableCapacity(for: profile.state), bytes < Self.estimatedDiskBytes {
            throw CoreFailure.lowDisk
        }
        try Task.checkCancellation()
        let runtime = RuntimeProvisioner(profileState: profile.state)
        progress(.checkTools)
        let environment = try await runtime.prepare(environment: commandEnvironment()) {
            progress(.runtime($0))
        }
        try Task.checkCancellation()
        let absent = missingRequired(environment)
        guard absent.isEmpty, let python = runtime.tool("python3", environment: environment) else {
            throw CoreFailure.missingTools(absent)
        }
        do {
            let handoffs = try lockHandoffs()
            defer { close(handoffs) }
            guard try currentPointer() == before else { throw CoreFailure.busy }
            if let active = before.active {
                try confirmNoUnfinishedHandoffs()
                if !Self.supportsRoutingRestore(active) {
                    guard let old = try? core(["doctor"], as: Doctor.self), old.version == "0.1.0" else {
                        throw CoreFailure.unknownRelease
                    }
                }
            }
            try saveBackup(pointer: before)
            if before.active == Self.coreSHA256 {
                progress(.repair)
                try repairPinnedFiles(using: captured, python: python, environment: environment)
            }
        }
        progress(.register)
        let result = try CoreIO.decode(InstallReceipt.self, from: CoreIO.runPython(
            python, ["-I", "-B", captured.path, "install", "--sha256", Self.coreSHA256,
                     "--expect-active", before.active ?? "none",
                     "--codex-home", profile.codexHomePath],
            environment: environment, working: profile.home, timeout: 720, action: "cài Core"
        ))
        guard result.sha256 == Self.coreSHA256 else { throw CoreFailure.inconsistentState }
        progress(.verifyInstallation)
        let observed = try snapshot()
        guard observed.activeHash == Self.coreSHA256, observed.phase == .installed,
              observed.dependencyState, observed.groups.allSatisfy({ $0.installedCount == $0.capabilityCount }),
              observed.native.filter({ $0.key != "seb" }).values.allSatisfy({ $0 == "ready" }) else {
            throw CoreFailure.inconsistentState
        }
        return observed
    }

    func rollback() throws -> CoreSnapshot {
        try mutating { try rollbackUnlocked() }
    }

    func backupRouting() throws -> CoreSnapshot {
        try mutating {
            try validateBinding()
            let pointer = try currentPointer()
            guard pointer.active != nil, pointer.pending == nil else { throw CoreFailure.unavailable }
            try saveBackup(pointer: pointer, manual: true)
            return try snapshot()
        }
    }

    func restoreBackup() throws -> CoreSnapshot {
        try mutating {
            try withRoutingLock {
                guard Self.supportsRoutingRestore(try currentPointer().active), let saved = latestBackup()?.routing else {
                    throw CoreFailure.noRoutingBackup
                }
                try updateRouting(affected: Self.managedModules, disabled: saved)
            }
            return try snapshot()
        }
    }

    func uninstall() throws -> CoreSnapshot {
        try mutating {
            try validateBinding()
            let pointer = try currentPointer()
            guard pointer.active != nil else { throw CoreFailure.unavailable }
            let handoffs = try maintenancePreflight(pointer)
            defer { if let handoffs { close(handoffs) } }
            try saveBackup(pointer: pointer)
            let link = RuntimeCodexPath(profile: profile)
            let environment = commandEnvironment()
            _ = try core(maintenanceArguments("uninstall", pointer), as: Empty.self, timeout: 220)
            let observed = try snapshot()
            guard observed.phase == .missing, observed.activeHash == nil else { throw CoreFailure.inconsistentState }
            if link.hasReceipt {
                try unlinkAfterUninstall(link, environment: environment, legacyHandoffs: handoffs)
                return try snapshot()
            }
            return observed
        }
    }

    private func unlinkAfterUninstall(_ link: RuntimeCodexPath, environment: [String: String],
                                      legacyHandoffs: Int32?) throws {
        let handoffs = legacyHandoffs == nil ? try lockHandoffs() : nil
        defer { if let handoffs { close(handoffs) } }
        let state = try acquireLock(in: profile.state)
        defer { close(state) }
        try validateBinding()
        let pointer = try currentPointer()
        guard pointer.active == nil, pointer.pending == nil else { throw CoreFailure.busy }
        try link.unlink(environment: environment)
    }

    func setRuntimePathLinked(_ linked: Bool) throws -> CoreSnapshot {
        try mutating {
            try validateBinding()
            let integration = RuntimeCodexPath(profile: profile)
            if linked { try integration.link(environment: commandEnvironment()) }
            else { try integration.unlink(environment: commandEnvironment()) }
            return try snapshot()
        }
    }

    func ceeTargets() throws -> [CEETarget] {
        try ceeTargets(backend: ceeBackend())
    }

    private func ceeTargets(backend: CEEBackend) throws -> [CEETarget] {
        try validateBinding()
        guard FileManager.default.fileExists(atPath: backend.state.appending(path: "registry.sqlite").path) else {
            return []
        }
        let targets = try cee(["target", "list"], on: backend, as: [CEETargetRecord].self)
        return targets.filter { !$0.removed }.map(\.display)
    }

    func setCEEMode(target id: String, project: String, mode: CEEMode) throws -> [CEETarget] {
        try mutating {
            let backend = ceeBackend()
            let selected = try ceeTarget(id, project: project, backend: backend)
            guard selected.allowedModes.contains(mode) else { throw CoreFailure.unsupportedTarget }
            _ = try cee(["target", "mode", id, mode.rawValue], on: backend, as: Empty.self)
            let observed = try ceeTargets(backend: backend)
            guard observed.first(where: { $0.id == id && $0.project == project })?.mode == mode
            else { throw CoreFailure.inconsistentState }
            return observed
        }
    }

    func ceeTargetDetails(_ id: String, project: String) throws -> CEETargetDetails {
        let backend = ceeBackend()
        _ = try ceeTarget(id, project: project, backend: backend)
        let history = try cee(["target", "history", id], on: backend, as: [CEEHistoryEntry].self)
        let changes: [CEEChangeProgress]?
        do {
            changes = try cee(["evolve", "queue", id], on: backend, as: [CEEChangeProgress].self)
        } catch CoreFailure.command, CoreFailure.inconsistentState, CoreFailure.timeout {
            changes = nil
        }
        let confirmed = try ceeTarget(id, project: project, backend: backend)
        return CEETargetDetails(target: confirmed, history: history, changes: changes)
    }

    func ceeVersionHistory(_ id: String, project: String, version: String) throws -> CEEVersionHistory {
        try validateBinding()
        guard Self.isIdentifier(id), Self.isIdentifier(project), version.isEmpty || Self.isIdentifier(version) else {
            throw CoreFailure.unsupportedTarget
        }
        let backend = ceeBackend()
        let environment = commandEnvironment()
        let archive = resources.appending(path: Self.archiveFilename)
        guard let python = RuntimeProvisioner(profileState: profile.state).tool("python3", environment: environment)
        else { throw CoreFailure.unavailable }
        guard try CoreIO.hash(archive) == Self.coreSHA256 else { throw CoreFailure.badPackage }
        return try CoreIO.decode(CEEVersionHistory.self, from: CoreIO.runPython(
            python, ["-I", "-B", resources.appending(path: "cee-version-history.py").path, archive.path,
                     CoreIO.nativeDirectoryPath(backend.state), profile.codexHomePath, id, project, version],
            environment: environment, working: profile.home, timeout: 20, action: "đọc lịch sử phiên bản CEE"
        ))
    }

    func ceeRetrospectivePrompt(_ id: String, project: String) throws -> String {
        let backend = ceeBackend()
        let selected = try ceeTarget(id, project: project, backend: backend)
        guard selected.mode != .off else { throw CoreFailure.unsupportedTarget }
        let account = profile.codexHomePath
        let command: String
        if let launcher = backend.standaloneLauncher {
            command = "Dùng launcher CEE tại \(launcher.path)."
        } else {
            command = """
            Dùng launcher \(profile.state.appending(path: "bin/sciric").path) với lệnh runtime cee.
            SCIRIC_STATE: \(profile.statePath)
            SCIRIC_CEE_STATE: \(CoreIO.nativeDirectoryPath(backend.state))
            """
        }
        return """
        Dùng $cee:cee-last để hồi cứu chủ đề Codex đang mở, với mục tiêu \(id) trong dự án \(project).
        CODEX_HOME: \(account)
        \(command)
        Xác nhận đúng hồ sơ, dự án, workspace và ID chủ đề từ phiên native hiện tại. Dừng nếu không xác minh được.
        Gọi learn start với đúng workspace và ID chủ đề, chỉ định --target \(id) --full. Giữ các biên nhận CEE
        theo hướng dẫn của skill. Chỉ đọc chủ đề này, trong phạm vi quyền mà CEE xác nhận.
        """
    }

    func ceeLessons(_ id: String, project: String, thread: String) throws -> CEELessonPreview {
        guard Self.isIdentifier(thread) else { throw CoreFailure.unsupportedTarget }
        return try ceeTopicOperation(id, project: project, thread: thread, [], as: CEELessonPreview.self)
    }

    func ceeNativeTopics(_ id: String, project: String) throws -> [CEENativeTopic] {
        try ceeTopicOperation(id, project: project, thread: "_", ["--list"], as: [CEENativeTopic].self)
    }

    func ceeRetrospectiveProgress(_ id: String, project: String, thread: String) throws -> CEERetrospectiveProgress {
        guard Self.isIdentifier(thread) else { throw CoreFailure.unsupportedTarget }
        return try ceeTopicOperation(id, project: project, thread: thread, ["--progress"], as: CEERetrospectiveProgress.self)
    }

    func beginCEERetrospective(_ id: String, project: String, thread: String,
                               full: Bool = false) throws -> CEERetrospectiveCheckpoint {
        guard Self.isIdentifier(thread) else { throw CoreFailure.unsupportedTarget }
        let flags = ["--start"] + (full ? ["--full"] : [])
        return try ceeTopicOperation(id, project: project, thread: thread, flags, as: CEERetrospectiveCheckpoint.self)
    }

    func assessCEERetrospective(_ id: String, project: String, thread: String, run: String,
                                 windows: Int) throws -> CoreCEEAssessmentResult {
        guard Self.isIdentifier(thread), run.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              profile.usesDefaultCodexHome, profile.codexDesktopExecutable != nil
        else { throw CoreFailure.ceeAssessmentHost }
        let options = try executionOptions()
        let decision = try options.preference.resolve(minimum: .medium, ceiling: options.ceiling,
                                                       advertised: options.advertised)
        let backend = ceeBackend()
        let progress = try ceeTopicOperation(id, project: project, thread: thread, ["--progress"],
                                             backend: backend, as: CEERetrospectiveProgress.self)
        guard progress.state == .pending, progress.run == run, progress.mode != .visible else {
            throw CoreFailure.unsupportedTarget
        }
        if progress.windows != windows { return CoreCEEAssessmentResult(status: "checkpoint_changed") }
        if progress.assessmentUnresolved == true { return CoreCEEAssessmentResult(status: "uncertain") }
        return try ceeTopicOperation(id, project: project, thread: thread,
            ["--assess", run, String(windows), decision.model, decision.effort.rawValue], backend: backend, timeout: 185,
            as: CoreCEEAssessmentResult.self)
    }

    private func ceeTopicOperation<T: Decodable>(_ id: String, project: String, thread: String,
                                                  _ flags: [String], backend selectedBackend: CEEBackend? = nil,
                                                  timeout: TimeInterval = 40, as type: T.Type) throws -> T {
        try validateBinding()
        let backend = selectedBackend ?? ceeBackend()
        let localCheckpoint = flags == ["--progress"]
        let desktop = profile.codexDesktopExecutable?.path ?? ""
        if !localCheckpoint {
            let selected = try ceeTarget(id, project: project, backend: backend)
            guard selected.mode != .off, !desktop.isEmpty else { throw CoreFailure.unsupportedTarget }
        }
        let environment = commandEnvironment()
        let archive = resources.appending(path: Self.archiveFilename)
        guard let python = RuntimeProvisioner(profileState: profile.state).tool("python3", environment: environment)
        else { throw CoreFailure.unavailable }
        guard try CoreIO.hash(archive) == Self.coreSHA256 else { throw CoreFailure.badPackage }
        return try CoreIO.decode(type, from: CoreIO.runPython(
            python, ["-I", "-B", resources.appending(path: "cee-lesson-preview.py").path,
                     archive.path, CoreIO.nativeDirectoryPath(backend.state), profile.codexHomePath, desktop,
                     id, project, thread] + flags,
            environment: environment, working: profile.home, timeout: timeout, action: "xem bài học CEE theo chủ đề"
        ))
    }

    func planCEERollback(_ target: CEETarget, candidate: String) throws -> CEERollback {
        let result = try ceeRollbackSelection(target.id, project: target.project,
                                              candidate: candidate, backend: ceeBackend())
        guard result.target == target.id, result.project == target.project, result.candidate == candidate
        else { throw CoreFailure.inconsistentState }
        return result
    }

    func ceeRollbackPrompt(_ plan: CEERollback) throws -> String {
        try confirmNoUnfinishedHandoffs()
        let backend = ceeBackend()
        let verified = try ceeRollbackSelection(plan.target, project: plan.project, candidate: plan.candidate,
                                                backend: backend, revision: plan.revision)
        guard verified.revision == plan.revision else { throw CoreFailure.inconsistentState }
        let launcher = backend.standaloneLauncher?.path ?? profile.state.appending(path: "bin/sciric").path
        let runtime = backend.standaloneLauncher == nil ? "runtime cee " : ""
        return """
        Dùng $cee:cee-last để khôi phục \(verified.package) từ v\(verified.activeVersion) về v\(verified.priorVersion)
        cho đúng mục tiêu \(verified.target), dự án \(verified.project).
        CODEX_HOME: \(profile.codexHomePath)
        SCIRIC_STATE: \(profile.statePath)
        SCIRIC_CEE_STATE: \(CoreIO.nativeDirectoryPath(backend.state))
        Xác minh lại hồ sơ, biên nhận, quyền rollback và bản cài hiện hành. Dừng nếu có tác vụ đang dùng plugin hoặc có thay đổi bảo trì đồng thời.
        Trong cửa sổ bảo trì đã được cấp quyền, dùng launcher \(launcher) với thao tác
        \(runtime)evolve restore \(verified.candidate) --release-window.
        Đối chiếu phiên bản khôi phục và đăng ký trong Codex CLI và Desktop trước khi báo kết quả.
        """
    }

    private func ceeRollbackSelection(_ id: String, project: String, candidate: String,
                                      backend: CEEBackend, revision: String? = nil) throws -> CEERollback {
        try validateBinding()
        guard Self.isIdentifier(id), Self.isIdentifier(project),
              candidate.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
        else { throw CoreFailure.unsupportedTarget }
        let environment = commandEnvironment()
        let archive = resources.appending(path: Self.archiveFilename)
        guard let python = RuntimeProvisioner(profileState: profile.state).tool("python3", environment: environment)
        else { throw CoreFailure.unavailable }
        guard try CoreIO.hash(archive) == Self.coreSHA256 else { throw CoreFailure.badPackage }
        let args = ["-I", "-B", resources.appending(path: "cee-release-rollback.py").path,
                    archive.path, CoreIO.nativeDirectoryPath(backend.state), profile.codexHomePath, id, project, candidate]
            + [revision].compactMap { $0 }
        return try CoreIO.decode(CEERollback.self, from: CoreIO.runPython(
            python, args, environment: environment, working: profile.home,
            timeout: 35, action: "kiểm tra khôi phục phiên bản CEE"
        ))
    }

    private func ceeTarget(_ id: String, project: String, backend: CEEBackend) throws -> CEETarget {
        guard Self.isIdentifier(id), Self.isIdentifier(project),
              let selected = try ceeTargets(backend: backend).first(where: { $0.id == id && $0.project == project }) else {
            throw CoreFailure.unsupportedTarget
        }
        return selected
    }

    private struct CEEBackend {
        let state: URL
        let standaloneLauncher: URL?
    }

    private func ceeBackend() -> CEEBackend {
        if usesStandaloneCEE {
            let state = profile.home.appending(path: ".local/share/cee")
            return CEEBackend(state: state, standaloneLauncher: state.appending(path: "bin/cee"))
        }
        return CEEBackend(state: profile.state.appending(path: "cee"), standaloneLauncher: nil)
    }

    private func cee<T: Decodable>(_ args: [String], on backend: CEEBackend, as type: T.Type) throws -> T {
        var environment = commandEnvironment()
        if let launcher = backend.standaloneLauncher {
            guard FileManager.default.isExecutableFile(atPath: launcher.path) else { throw CoreFailure.unavailable }
            environment.removeValue(forKey: "SCIRIC_CEE_STATE")
            let data = try CoreIO.run(launcher, args, environment: environment,
                                      working: profile.home, timeout: 30, action: "đọc hoặc cập nhật CEE")
            return try CoreIO.decode(type, from: data)
        }
        environment["SCIRIC_CEE_STATE"] = CoreIO.nativeDirectoryPath(backend.state)
        return try core(["runtime", "cee"] + args, as: type, environment: environment)
    }
}

extension CoreController {
    private var executionPolicyFile: URL { profile.state.appending(path: "panel-execution.json") }

    private func executionPreference() throws -> CoreExecutionPolicy {
        guard FileManager.default.fileExists(atPath: executionPolicyFile.path) else { return CoreExecutionPolicy() }
        return try CoreIO.read(CoreExecutionPolicy.self, from: executionPolicyFile)
    }

    func executionOptions() throws -> CoreExecutionOptions {
        try executionOptions(preference: executionPreference())
    }

    private func executionOptions(preference: CoreExecutionPolicy) throws -> CoreExecutionOptions {
        try validateBinding()
        guard let policy = try croWorkflowPolicy(),
              policy.default_model == CoreExecutionPolicy.allowedModel,
              let ceiling = CROExecutionEffort(rawValue: policy.max_effort.rawValue)
        else { throw CoreExecutionPolicy.Failure.host }
        let efforts = try CoreHostProbe.executionEfforts(profile, environment: commandEnvironment())
        return CoreExecutionOptions(preference: preference, ceiling: ceiling, advertised: efforts)
    }

    func saveExecutionPreference(_ requested: CoreExecutionPolicy, replacing previous: CoreExecutionPolicy) throws -> CoreExecutionOptions {
        try mutating {
            let before = try currentPointer()
            let options = try executionOptions(preference: requested)
            guard options.choices.contains(requested.effort) else { throw CoreExecutionPolicy.Failure.conflict }
            let fd = try acquireLock(in: profile.state)
            defer { close(fd) }
            guard try currentPointer() == before, try executionPreference() == previous else {
                throw CoreExecutionPolicy.Failure.stale
            }
            guard let workflow = try croWorkflowPolicy(), workflow.default_model == CoreExecutionPolicy.allowedModel,
                  workflow.max_effort.rawValue == options.ceiling.rawValue else {
                throw CoreExecutionPolicy.Failure.stale
            }
            try CoreIO.replacePrivate(JSONEncoder().encode(requested), at: executionPolicyFile)
            guard try executionPreference() == requested else { throw CoreExecutionPolicy.Failure.stale }
            return options
        }
    }

    func codexAccountUsage() throws -> CoreCodexAccountUsage? {
        try validateBinding()
        return try CoreHostProbe.accountUsage(profile, environment: commandEnvironment())
    }

    private struct CapabilityCatalog: Decodable {
        let baseline: String
        let capabilities: [CoreCapability]
    }

    private struct Pointer: Codable, Equatable {
        let active: String?
        let previous: String?
        let pending: String?
    }

    private struct Doctor: Decodable {
        let version: String
        let native: [String: String]
        let disabled: [String]
        let seb_client_enabled: Bool
    }

    private struct ModuleRecord: Decodable {
        let id: String
        let enabled: Bool
        let native: String
        let version: String
        let dependencies: [String]
    }

    private struct DependencyReceipt: Decodable {
        let python: String
        let node_path: String
    }

    private struct Empty: Decodable {}
    private struct InstallReceipt: Decodable { let sha256: String }
    private struct StateBinding: Decodable { let home: String }

    private struct Life: Decodable {
        let status: String?
        let managed: [String]?
        let last_tick: Tick?
        struct Tick: Decodable { let at: Int? }
        var summary: String {
            if status == "unmanaged" { return "Ngoài bộ thu do Core quản lý" }
            guard let managed, !managed.isEmpty else { return "Không có bộ thu đang bật" }
            guard let timestamp = last_tick?.at else { return "Đã đăng ký. Chưa có biên nhận hoạt động." }
            let stamp = Date(timeIntervalSince1970: TimeInterval(timestamp))
                .formatted(date: .abbreviated, time: .shortened)
            return "\(managed.map { $0.uppercased() }.joined(separator: ", ")) · Lần ghi nhận \(stamp)"
        }
    }

    private struct CEETargetRecord: Decodable {
        struct Descriptor: Decodable {
            struct Scope: Decodable { let package: String }
            let project: String
            let kind: String
            let scope: Scope
            enum CodingKeys: String, CodingKey { case project, kind, scope, source }
            let hasSource: Bool
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                project = try container.decode(String.self, forKey: .project)
                kind = try container.decode(String.self, forKey: .kind)
                scope = try container.decode(Scope.self, forKey: .scope)
                hasSource = try container.contains(.source) && !container.decodeNil(forKey: .source)
            }
        }
        let id: String
        let effective_mode: CEEMode
        let removed: Bool
        let paused: Bool
        let descriptor: Descriptor
        var display: CEETarget {
            var allowed: [CEEMode] = [.off]
            if !paused, !["builtin", "protected", "locked"].contains(descriptor.kind) {
                allowed.append(.observe)
                if descriptor.kind == "owned", descriptor.hasSource,
                   !["cee", "cro"].contains(descriptor.scope.package.lowercased()) {
                    allowed.append(.evolve)
                }
            }
            return CEETarget(id: id, project: descriptor.project, mode: effective_mode, allowedModes: allowed)
        }
    }

    private struct Group: Sendable {
        let id: String
        let title: String
        let modules: [String]
        let count: Int
    }

    private static let groups = [
        Group(id: "cro", title: "CRO", modules: ["cro"], count: 1),
        Group(id: "cee", title: "CEE", modules: ["cee", "builder-skill", "builder-plugin"], count: 3),
        Group(id: "eb", title: "Editorial Board", modules: ["eb"], count: 2),
        Group(id: "aps", title: "Academic Presentation Studio", modules: ["aps"], count: 7),
        Group(id: "bss", title: "Bioinformatics Software Studio", modules: ["bss"], count: 13),
    ]

    private static let providerIDs = [
        "cro": "cro", "cee": "cee", "builder-skill": "cee", "builder-plugin": "cee",
        "eb": "editorial-board", "aps": "academic-presentation-studio",
        "bss": "bioinformatics-software-studio"
    ]

    private func catalog() throws -> [CoreCapability] {
        let spec = try CoreIO.read(CapabilityCatalog.self, from: resources.appending(path: "open-beta-capabilities.json"))
        let rows = spec.capabilities
        let accepted = Set(Self.groups.flatMap(\.modules))
        guard spec.baseline == "60ffb1d9f281776d0f46a765878bd737bc1bb3fe",
              rows.count == 26, Set(rows.map(\.entrypoint)).count == 26, Set(rows.map(\.id)).count == 26,
              Set(rows.map(\.module)) == accepted,
              Self.groups.allSatisfy({ group in rows.filter { group.modules.contains($0.module) }.count == group.count }) else {
            throw CoreFailure.badCatalog
        }
        return rows
    }

    private func readyStatus(for id: String, native: String, tools: [String],
                             dependencies: Bool) -> String {
        guard native == "ready" else { return native }
        if tools.contains("codex") || tools.contains("python3.14") { return "Thiếu công cụ Core" }
        if id == "aps", !dependencies || tools.contains("node") || tools.contains("npm") {
            return "Thiếu phụ thuộc Python hoặc Node"
        }
        return native
    }

    private func commandEnvironment() -> [String: String] {
        let base = [
            "HOME": profile.homePath,
            "CODEX_HOME": profile.codexHomePath,
            "SCIRIC_STATE": profile.statePath,
            "LANG": "en_US.UTF-8",
            "PATH": (runtimePaths.map(\.path) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
                .joined(separator: ":"),
            "PYTHONNOUSERSITE": "1",
        ]
        var env = RuntimeProvisioner(profileState: profile.state).environment(base: base)
        if !usesStandaloneCEE {
            env["SCIRIC_CEE_STATE"] = CoreIO.nativeDirectoryPath(profile.state.appending(path: "cee"))
        }
        return env
    }

    private var usesStandaloneCEE: Bool {
        profile.usesDefaultDesktopProfile
            && FileManager.default.isExecutableFile(atPath: profile.home.appending(path: ".local/share/cee/bin/cee").path)
    }

    private func missingRequired(_ env: [String: String]) -> [String] {
        let provisioner = RuntimeProvisioner(profileState: profile.state)
        return ["python3", "codex", "node", "npm", "ffmpeg", "ffprobe"].compactMap { name in
            provisioner.tool(name, environment: env) == nil ? (name == "python3" ? "python3.14" : name) : nil
        }
    }

    private func missingOptional(_ env: [String: String]) -> [String] {
        let provisioner = RuntimeProvisioner(profileState: profile.state)
        return ["git", "soffice", "pdftoppm", "pdftotext"].filter {
            provisioner.tool($0, environment: env) == nil
        }
    }

    private func nativeProviders() -> [String: String] {
        let env = commandEnvironment()
        guard let python = RuntimeProvisioner(profileState: profile.state).tool("python3", environment: env)
        else { return [:] }
        let inspect = """
        import json, pathlib, sys, tomllib
        p = pathlib.Path(sys.argv[1])
        if not p.is_file():
            print("{}")
        else:
            if p.stat().st_size > 524288:
                raise ValueError("configuration exceeds size limit")
            with p.open("rb") as stream:
                plugins = tomllib.load(stream).get("plugins", {})
            allowed = set(sys.argv[2:])
            matches = {}
            for key, table in plugins.items():
                name, sep, provider = key.partition("@")
                if sep and name in allowed and table.get("enabled") is True:
                    matches.setdefault(name, []).append(provider)
            print(json.dumps(matches))
        """
        let argv = ["-I", "-B", "-c", inspect, profile.codexHome.appending(path: "config.toml").path]
            + Array(Set(Self.providerIDs.values))
        let result = try? CoreIO.decode([String: [String]].self, from: CoreIO.runPython(
            python, argv, environment: env, working: profile.home, timeout: 10, action: "đọc nguồn mô-đun"
        ))
        return Self.providerIDs.reduce(into: [:]) { values, pair in
            guard let sources = result?[pair.value], sources.count == 1, let source = sources.first,
                  Self.isIdentifier(source) else { return }
            values[pair.key] = source
        }
    }

    private func core<T: Decodable>(_ argv: [String], as type: T.Type, timeout: TimeInterval = 30,
                                     working: URL? = nil, environment: [String: String]? = nil) throws -> T {
        let launcher = profile.state.appending(path: "bin/sciric")
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else { throw CoreFailure.unavailable }
        let env = environment ?? commandEnvironment()
        guard let python = RuntimeProvisioner(profileState: profile.state).tool("python3", environment: env)
        else { throw CoreFailure.missingTools(["python3.14"]) }
        return try CoreIO.decode(type, from: CoreIO.runPython(
            python, ["-I", "-B", launcher.path] + argv, environment: env, working: working ?? profile.home,
            timeout: timeout, action: argv.first ?? "Core"
        ))
    }

    private func currentPointer() throws -> Pointer {
        let path = profile.state.appending(path: "release.json")
        if !FileManager.default.fileExists(atPath: path.path) { return Pointer(active: nil, previous: nil, pending: nil) }
        let pointer = try CoreIO.read(Pointer.self, from: path)
        guard [pointer.active, pointer.previous, pointer.pending].compactMap({ $0 }).allSatisfy({
            $0.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil
        }) else { throw CoreFailure.inconsistentState }
        return pointer
    }

    private func validateBinding() throws {
        let file = profile.state.appending(path: "native-home.json")
        if FileManager.default.fileExists(atPath: file.path) {
            let value = try CoreIO.read(StateBinding.self, from: file)
            guard value.home.hasPrefix("/"),
                  CoreIO.nativeDirectoryPath(URL(filePath: value.home)).utf8.elementsEqual(
                    CoreIO.nativeDirectoryPath(profile.codexHome).utf8
                  )
            else { throw CoreFailure.inconsistentState }
        }
    }

    private func rollbackUnlocked() throws -> CoreSnapshot {
        try validateBinding()
        let pointer = try currentPointer()
        let handoffs = try maintenancePreflight(pointer)
        defer { if let handoffs { close(handoffs) } }
        guard let previous = pointer.previous,
              FileManager.default.fileExists(atPath: profile.state.appending(path: "releases/\(previous)/release-manifest.json").path)
        else { throw CoreFailure.noBackup }
        try saveBackup(pointer: pointer)
        _ = try core(maintenanceArguments("rollback", pointer), as: Empty.self, timeout: 220)
        let result = try snapshot()
        guard result.phase == .installed, result.activeHash == previous else { throw CoreFailure.inconsistentState }
        return result
    }

    private func maintenancePreflight(_ pointer: Pointer) throws -> Int32? {
        let fd = try lockHandoffs()
        do {
            guard try currentPointer() == pointer else { throw CoreFailure.busy }
            try confirmNoUnfinishedHandoffs()
        } catch {
            close(fd)
            throw error
        }
        if Self.supportsGuardedMaintenance(pointer.active ?? pointer.previous) {
            // The Core installer owns the lock in its child process.
            close(fd)
            return nil
        }
        return fd
    }

    private func maintenanceArguments(_ action: String, _ pointer: Pointer) -> [String] {
        if Self.supportsGuardedMaintenance(pointer.active ?? pointer.previous) {
            var args = [action, "--expect-active", pointer.active ?? "none"]
            if action == "rollback", let previous = pointer.previous {
                args += ["--expect-previous", previous]
            }
            return args
        }
        return [action]
    }

    private static func supportsGuardedMaintenance(_ release: String?) -> Bool {
        release == coreSHA256 || release == previousCoreSHA256
    }

    private static func supportsRoutingRestore(_ active: String?) -> Bool {
        supportsGuardedMaintenance(active)
    }

    private func lockHandoffs() throws -> Int32 {
        let directory = profile.state.appending(path: "runs")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return try acquireLock(in: directory)
    }

    private func acquireLock(in directory: URL) throws -> Int32 {
        try requireOwnedDirectory(directory)
        var info = stat()
        let path = directory.appending(path: ".lock")
        let fd = open(path.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CoreFailure.inconsistentState }
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw CoreFailure.busy
        }
        return fd
    }

    private func requireOwnedDirectory(_ directory: URL) throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid()
        else { throw CoreFailure.inconsistentState }
    }

    private func confirmNoUnfinishedHandoffs() throws {
        let root = profile.state.appending(path: "runs")
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        struct Run: Decodable {
            struct Result: Decodable { let status: String }
            let result: Result
        }
        let entries = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                                 options: [.skipsHiddenFiles])
        guard entries.count <= 4096 else { throw CoreFailure.busy }
        for file in entries where file.pathExtension == "json" {
            if try CoreIO.read(Run.self, from: file).result.status == "pending" { throw CoreFailure.busy }
        }
    }

    private struct Backup: Codable {
        let active: String?
        let previous: String?
        let savedAt: Date
        let disabledModules: [String]?

        var routing: Set<String>? {
            guard let disabledModules else { return nil }
            let selection = Set(disabledModules)
            guard selection.count == disabledModules.count, selection.isSubset(of: CoreController.managedModules)
            else { return nil }
            return selection
        }
    }

    private static let managedModules = Set(groups.flatMap(\.modules))
    private var backupFolder: URL { profile.state.appending(path: "panel-backups") }
    private var manualBackup: URL { backupFolder.appending(path: "routing.json") }
    private var automaticBackup: URL { backupFolder.appending(path: "latest.json") }
    private var settingsFile: URL { profile.state.appending(path: "settings.json") }

    private func saveBackup(pointer: Pointer, manual: Bool = false) throws {
        guard pointer.active != nil else { return }
        let fd = try acquireLock(in: profile.state)
        defer { close(fd) }
        try validateBinding()
        guard try currentPointer() == pointer else { throw CoreFailure.busy }
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try requireOwnedDirectory(backupFolder)
        let disabled: [String]?
        do {
            disabled = try disabledModules(in: routingSettings()).intersection(Self.managedModules).sorted()
        } catch {
            if manual { throw error }
            if (try? CoreIO.read(Backup.self, from: automaticBackup)) != nil { return }
            disabled = nil
        }
        let record = Backup(active: pointer.active, previous: pointer.previous, savedAt: Date(),
                            disabledModules: disabled)
        let data = try JSONEncoder().encode(record)
        try CoreIO.replacePrivate(data, at: manual ? manualBackup : automaticBackup)
    }

    private func latestBackup() -> (url: URL, routing: Set<String>?)? {
        guard (try? requireOwnedDirectory(backupFolder)) != nil else { return nil }
        var info = stat()
        let backup = lstat(manualBackup.path, &info) == 0 ? manualBackup : automaticBackup
        guard lstat(backup.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid()
        else { return nil }
        let record = try? CoreIO.read(Backup.self, from: backup)
        return (backup, record?.routing)
    }

    private func withRoutingLock(_ body: () throws -> Void) throws {
        let fd = try acquireLock(in: profile.state)
        defer { close(fd) }
        try validateBinding()
        let pointer = try currentPointer()
        guard pointer.active != nil, pointer.pending == nil,
              !FileManager.default.fileExists(atPath: profile.state.appending(path: "native-transition.json").path)
        else { throw CoreFailure.unavailable }
        try body()
    }

    private func updateRouting(affected: Set<String>, disabled selected: Set<String>) throws {
        var settings = try routingSettings()
        let existing = try disabledModules(in: settings)
        let updated = existing.subtracting(affected).union(selected)
        if updated != existing {
            settings["disabled"] = updated.sorted()
            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
            try CoreIO.replacePrivate(data, at: settingsFile)
        }
        guard try disabledModules(in: routingSettings()) == updated else {
            throw CoreFailure.inconsistentState
        }
    }

    private func routingSettings() throws -> [String: Any] {
        var info = stat()
        guard lstat(settingsFile.path, &info) == 0 else {
            if errno == ENOENT { return ["disabled": [String](), "seb": ["enabled": false]] }
            throw CoreFailure.inconsistentState
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_size <= 8_388_608,
              let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsFile)) as? [String: Any]
        else { throw CoreFailure.inconsistentState }
        return settings
    }

    private func disabledModules(in settings: [String: Any]) throws -> Set<String> {
        guard let value = settings["disabled"] else { return [] }
        guard let disabled = value as? [String] else { throw CoreFailure.inconsistentState }
        return Set(disabled)
    }

    private static func isIdentifier(_ value: String) -> Bool {
        value.range(of: "^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$", options: .regularExpression) != nil
    }

    private func mutating<T>(_ action: () throws -> T) throws -> T {
        guard !changing else { throw CoreFailure.busy }
        changing = true
        defer { changing = false }
        return try action()
    }
}

enum CoreIO {
    static func availableCapacity(for destination: URL) -> Int64? {
        var directory = destination
        while !FileManager.default.fileExists(atPath: directory.path) {
            let parent = directory.deletingLastPathComponent()
            guard parent.path != directory.path else { return nil }
            directory = parent
        }
        let volumePath = directory.resolvingSymlinksInPath()
        let values = try? volumePath.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Preserve the directory spelling returned by macOS when passing a path
    /// to the Core CLI, which compares persisted paths byte for byte.
    static func nativeDirectoryPath(_ directory: URL) -> String {
        let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if descriptor >= 0 {
            defer { close(descriptor) }
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(descriptor, F_GETPATH, &buffer) == 0 {
                return String(cString: buffer)
            }
        }
        if descriptor < 0, errno == ENOENT {
            let parent = directory.deletingLastPathComponent()
            if parent.path != directory.path {
                let prefix = nativeDirectoryPath(parent)
                return prefix == "/" ? prefix + directory.lastPathComponent : prefix + "/" + directory.lastPathComponent
            }
        }
        return directory.path
    }

    /// Foundation Process decomposes Unicode in argv and envp on macOS. Use
    /// an ASCII carrier and exec the same Python with the original strings.
    static func runPython(_ executable: URL, _ arguments: [String], environment: [String: String],
                          working: URL, timeout: TimeInterval, action: String) throws -> Data {
        struct Invocation: Encodable {
            let arguments: [String]
            let environment: [String: String]
        }
        let invocation = Invocation(arguments: arguments, environment: environment)
        let encoded = try JSONEncoder().encode(invocation).base64EncodedString()
        let bootstrap = """
        import base64, json, os, re, sys, tomllib
        from pathlib import Path
        call = json.loads(base64.b64decode(os.environ["SCIRIC_PANEL_PYTHON"], validate=True))
        env = call["environment"]
        # Preserve the spelling used by an existing managed marketplace after
        # verifying that it resolves to the selected Core state directory.
        root = env.get("SCIRIC_STATE")
        home = env.get("CODEX_HOME")
        if root and home:
            config = Path(home) / "config.toml"
            try:
                if config.is_file() and config.stat().st_size <= 524288:
                    with config.open("rb") as stream:
                        market = tomllib.load(stream).get("marketplaces", {}).get("sciric-unified-local", {})
                    if market.get("source_type") == "local":
                        source = Path(market["source"]).resolve(strict=True)
                        release = source.parent
                        parent = release.parent
                        if (source.name == "native" and parent.name == "releases"
                                and re.fullmatch(r"[a-f0-9]{64}", release.name)
                                and (release / "release-manifest.json").is_file()
                                and parent.parent.samefile(root)):
                            env["SCIRIC_STATE"] = str(parent.parent)
            except (OSError, ValueError, KeyError, TypeError, AttributeError):
                pass
        os.execve(sys.executable, [sys.executable, *call["arguments"]], env)
        """
        var carrier = environment
        carrier["SCIRIC_PANEL_PYTHON"] = encoded
        return try run(executable, ["-I", "-B", "-c", bootstrap], environment: carrier,
                       working: working, timeout: timeout, action: action)
    }
    static func privateDirectory(in root: URL, prefix: String) throws -> URL {
        let path = root.appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return path
    }

    static func writePrivate(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw CoreFailure.inconsistentState }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try output.write(contentsOf: data)
            try output.synchronize()
            try output.close()
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func replacePrivate(_ data: Data, at url: URL) throws {
        let folder = try privateDirectory(in: url.deletingLastPathComponent(), prefix: ".sciric-write")
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = folder.appending(path: url.lastPathComponent)
        try writePrivate(data, to: staged)
        guard rename(staged.path, url.path) == 0 else { throw CoreFailure.inconsistentState }
    }

    static func read<T: Decodable>(_ type: T.Type, from path: URL) throws -> T {
        let info = try path.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size <= 8_388_608 else { throw CoreFailure.inconsistentState }
        return try decode(type, from: Data(contentsOf: path))
    }

    static func readPrivate<T: Decodable>(_ type: T.Type, from path: URL) throws -> T {
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CoreFailure.inconsistentState }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? stream.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_nlink == 1, (1...65536).contains(info.st_size),
              let data = try stream.read(upToCount: 65537), data.count == info.st_size
        else { throw CoreFailure.inconsistentState }
        return try decode(type, from: data)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw CoreFailure.inconsistentState }
    }

    static func hash(_ url: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var sha = SHA256()
        while let chunk = try input.read(upToCount: 128 * 1024), !chunk.isEmpty {
            sha.update(data: chunk)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func run(_ executable: URL, _ arguments: [String], environment: [String: String],
                    working: URL, timeout: TimeInterval, action: String) throws -> Data {
        let temporary = try privateDirectory(in: FileManager.default.temporaryDirectory, prefix: "sciric-panel-io")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let stdout = temporary.appending(path: "stdout.json")
        FileManager.default.createFile(atPath: stdout.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let handle = try FileHandle(forWritingTo: stdout)
        defer { try? handle.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = working
        process.environment = environment
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let stopped = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in stopped.signal() }
        do { try process.run() }
        catch { throw CoreFailure.command(action) }
        if stopped.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if stopped.wait(timeout: .now() + 5) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            throw CoreFailure.timeout
        }
        guard process.terminationStatus == 0 else { throw CoreFailure.command(action) }
        let bytes = try stdout.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard bytes <= 8_388_608 else { throw CoreFailure.inconsistentState }
        return try Data(contentsOf: stdout)
    }
}

enum BuilderKind: String, Decodable, Sendable {
    case skill, plugin
}

struct BuilderRequest: Sendable {
    enum Status: String, Decodable, Sendable {
        case prepared, pending, blocked, failed, completed, changed
        case previousRelease = "previous-release"
    }

    let file: URL
    let kind: BuilderKind
    let status: Status
    let outputCount: Int
    let findingCount: Int
    let sha256: String
}

extension CoreController {
    private static let builderAcceptance = "Kết quả được kiểm thử và phản biện độc lập trước khi bàn giao."

    func builderLaunch(_ request: BuilderRequest, resuming: Bool = false) throws -> CoreBuilderLaunch {
        let verified = try readBuilderRequest(request.file)
        let acceptable: [BuilderRequest.Status] = resuming ? [.pending, .blocked, .failed] : [.prepared]
        guard acceptable.contains(verified.status), verified.sha256 == request.sha256 else {
            throw CoreFailure.unsupportedTarget
        }
        guard let release = try currentPointer().active else { throw CoreFailure.unavailable }
        let environment = commandEnvironment()
        let cee = environment["SCIRIC_CEE_STATE"].map { URL(filePath: $0) }
            ?? profile.home.appending(path: ".local/share/cee")
        let workspace = CoreIO.nativeDirectoryPath(verified.file.deletingLastPathComponent())
        guard profile.statePath.hasPrefix(workspace + "/"),
              CoreIO.nativeDirectoryPath(cee).hasPrefix(workspace + "/") else { throw CoreFailure.builderScope }
        let options = try executionOptions()
        let decision = try options.preference.resolve(minimum: .medium, ceiling: options.ceiling,
                                                      advertised: options.advertised)
        return CoreBuilderLaunch(request: verified, profile: profile, environment: environment, decision: decision,
                                 receiptPath: try builderReceiptPath(for: verified, create: true),
                                 release: release, ceeState: cee)
    }

    func reconcileBuilder(_ request: BuilderRequest) async throws -> CoreBuilderHostReceipt? {
        let verified = try readBuilderRequest(request.file)
        guard verified.sha256 == request.sha256, verified.status != .changed, verified.status != .previousRelease
        else { throw CoreFailure.inconsistentState }
        guard let release = try currentPointer().active else { throw CoreFailure.unavailable }
        let host = CoreBuilderHost(request: verified, receiptPath: try builderReceiptPath(for: verified))
        return try await host.reconcile(profile: profile, release: release, environment: commandEnvironment())
    }

    func verifyManualBuilderHandoff(_ request: BuilderRequest) throws {
        let path = try builderReceiptPath(for: request, create: true)
        let lease = try CoreBuilderHost.lockReceipt(path)
        defer { try? lease.close() }
        var info = stat()
        if lstat(path.path, &info) != 0, errno == ENOENT { return }
        let receipt = try CoreIO.readPrivate(CoreBuilderHostReceipt.self, from: path)
        guard receipt.requestSHA == request.sha256, receipt.status == .failed,
              receipt.handoff == nil, receipt.turn == nil
        else { throw CoreFailure.busy }
    }

    private func builderReceiptPath(for request: BuilderRequest, create: Bool = false) throws -> URL {
        let roots = profile.home.appending(path: "Library/Application Support/SciRIC Control Panel")
        let scope = SHA256.hash(data: Data((profile.statePath + "\0" + profile.codexHomePath).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let directory = roots.appending(path: scope)
        let identifier = request.file.deletingPathExtension().lastPathComponent
        guard Self.isIdentifier(identifier) else { throw CoreFailure.inconsistentState }
        var info = stat()
        if lstat(directory.path, &info) != 0, errno == ENOENT {
            if !create { return directory.appending(path: identifier + ".json") }
            try FileManager.default.createDirectory(at: roots, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard roots.resolvingSymlinksInPath().path == roots.path else { throw CoreFailure.inconsistentState }
            guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw CoreFailure.inconsistentState }
        }
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw CoreFailure.inconsistentState }
        return directory.appending(path: identifier + ".json")
    }

    func prepareBuilder(_ kind: BuilderKind, workspace: URL, goal: String) throws -> BuilderRequest {
        try mutating {
            try validateBinding()
            let name = goal.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = workspace.resolvingSymlinksInPath()
            let state = profile.state.resolvingSymlinksInPath()
            let codex = profile.codexHome.resolvingSymlinksInPath()
            guard workspace.isFileURL, !name.isEmpty, name.count <= 3000,
                  target.path != "/", target.path != profile.home.resolvingSymlinksInPath().path,
                  target.pathComponents.starts(with: state.pathComponents) == false,
                  (target.pathComponents.starts(with: codex.pathComponents) == false
                    || (target.pathComponents.starts(with: codex.appending(path: "worktrees").pathComponents)
                        && FileManager.default.fileExists(atPath: target.appending(path: ".git").path))),
                  try target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw CoreFailure.unsupportedTarget
            }
            let pointer = try currentPointer()
            guard pointer.active != nil, pointer.pending == nil else { throw CoreFailure.unavailable }
            let modules = try core(["modules"], as: [ModuleRecord].self)
            guard let builder = modules.first(where: { $0.id == "builder-\(kind.rawValue)" }),
                  builder.enabled, builder.native == "ready",
                  builder.dependencies.allSatisfy({ dependency in
                      modules.contains { $0.id == dependency && $0.enabled && $0.native == "ready" }
                  }) else { throw CoreFailure.unsupportedTarget }
            let locations = try [state, codex, target].map { url in
                guard let canonical = realpath(url.path, nil) else { throw CoreFailure.inconsistentState }
                defer { free(canonical) }
                // Foundation and the native CLI can spell the same macOS path differently.
                return String(cString: canonical).precomposedStringWithCanonicalMapping
            }
            let binding = (locations + [kind.rawValue, name]).joined(separator: "\0")
            let tag = SHA256.hash(data: Data(binding.utf8)).map { String(format: "%02x", $0) }.joined()
            let id = "panel-builder-\(UUID().uuidString.lowercased())-\(tag)"
            let request: [String: Any] = [
                "schema": "1.0",
                "id": id, "goal": name,
                "module": "builder-\(kind.rawValue)",
                "capability": "cee-build-\(kind.rawValue)",
                "inputs": [], "acceptance": [Self.builderAcceptance],
                "permissions": [], "limits": [:]
            ]
            let path = target.appending(path: "\(id).json")
            let data = try JSONSerialization.data(withJSONObject: request, options: [.prettyPrinted, .sortedKeys])
            guard try currentPointer() == pointer else { throw CoreFailure.busy }
            // The native host owns the first execution handoff.
            try CoreIO.writePrivate(data, to: path)
            let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return BuilderRequest(file: path, kind: kind, status: .prepared, outputCount: 0, findingCount: 0, sha256: sha256)
        }
    }

    func readBuilderRequest(_ file: URL) throws -> BuilderRequest {
        try validateBinding()
        guard file.isFileURL, file.pathExtension == "json", Self.isIdentifier(file.deletingPathExtension().lastPathComponent)
        else { throw CoreFailure.unsupportedTarget }
        let pointer = try currentPointer()
        let env = commandEnvironment()
        guard let active = pointer.active, pointer.pending == nil,
              let python = RuntimeProvisioner(profileState: profile.state).tool("python3", environment: env)
        else { throw CoreFailure.unavailable }
        let source = """
        import base64, hashlib, json, os, re, stat, sys, unicodedata
        from pathlib import Path
        state, active, request_path, acceptance_utf8 = sys.argv[1:]
        acceptance = base64.b64decode(acceptance_utf8, validate=True).decode("utf-8")
        state = Path(state).resolve(strict=True)
        codex = Path(os.environ["CODEX_HOME"]).resolve(strict=True)
        release = state / "releases" / active
        if release.resolve(strict=True) != release:
            raise ValueError("unexpected Core release path")
        sys.path.insert(0, str(release))
        from sciric.contracts import json_digest, task_request, task_result
        from sciric.execution import check_artifacts

        def read_private(path):
            with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as stream:
                info = os.fstat(stream.fileno())
                if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                        or info.st_mode & 0o077 or info.st_nlink != 1):
                    raise ValueError("expected an owner-only request or result")
                content = stream.read(1_048_577)
                if len(content) > 1_048_576:
                    raise ValueError("request or result exceeds the local inspection bound")
                return content

        path = Path(request_path)
        workspace = path.parent.resolve(strict=True)
        data = read_private(path)
        sha256 = hashlib.sha256(data).hexdigest()
        request = task_request(json.loads(data))
        task_id = request["id"]
        kind = {"builder-skill": "skill", "builder-plugin": "plugin"}.get(request["module"])
        match = re.fullmatch(r"panel-builder-[a-f0-9-]{36}(?:-([a-f0-9]{64}))?", task_id)
        if (not kind or request["capability"] != f"cee-build-{kind}" or task_id != path.stem or not match
                or request["inputs"] or request["permissions"] or request["limits"]
                or request["acceptance"] != [acceptance]):
            raise ValueError("select a Builder request saved by the Panel")
        tag = match[1]
        if tag is not None:
            locations = [unicodedata.normalize("NFC", str(path)) for path in (state, codex, workspace)]
            binding = "\\0".join((*locations, kind, request["goal"]))
            if hashlib.sha256(binding.encode()).hexdigest() != tag:
                raise ValueError("the prepared request changed or belongs to another profile")
        try:
            record = json.loads(read_private(state / "runs" / f"{task_id}.json"))
        except FileNotFoundError:
            if tag is None:
                raise ValueError("the earlier Panel request has no issued handoff in this profile")
            print(json.dumps({"kind": kind, "status": "prepared", "outputCount": 0, "findingCount": 0,
                              "sha256": sha256}))
        else:
            prior_workspace = Path(record["workspace"])
            if record["request"] != json_digest(request) or not prior_workspace.samefile(workspace):
                raise ValueError("request differs from the issued Core handoff")
            route = record["route"]["display"]
            if route["invocation"] != f"$cee:cee-build-{kind}":
                raise ValueError("result belongs to another capability")
            result = task_result(record["result"])
            if result["id"] != task_id or result["status"] == "routed":
                raise ValueError("result does not match the Builder task")
            status = result["status"]
            try:
                check_artifacts(request["inputs"], workspace)
                check_artifacts(result["outputs"], workspace, outputs=True)
            except (OSError, ValueError):
                status = "changed"
            recorded_release = unicodedata.normalize("NFC", route["release_path"])
            if status not in {"completed", "changed"} and recorded_release != unicodedata.normalize("NFC", str(release)):
                status = "previous-release"
            print(json.dumps({"kind": kind, "status": status,
                              "outputCount": len(result["outputs"]) if status != "changed" else 0,
                              "findingCount": len(result["open_findings"]), "sha256": sha256}))
        """
        struct Receipt: Decodable {
            let kind: BuilderKind
            let status: BuilderRequest.Status
            let outputCount: Int
            let findingCount: Int
            let sha256: String
        }
        let receipt = try CoreIO.decode(Receipt.self, from: CoreIO.runPython(
            python, ["-I", "-B", "-c", source, profile.statePath, active, file.path,
                     Data(Self.builderAcceptance.utf8).base64EncodedString()],
            environment: env, working: profile.home, timeout: 15, action: "đọc yêu cầu Builder"
        ))
        guard try currentPointer() == pointer else { throw CoreFailure.busy }
        return BuilderRequest(file: file, kind: receipt.kind, status: receipt.status,
                              outputCount: receipt.outputCount, findingCount: receipt.findingCount, sha256: receipt.sha256)
    }
}

enum CROWorkflowMode: String, CaseIterable, Decodable, Sendable {
    case observe, advisory, active
}

enum CROEffortCeiling: String, CaseIterable, Decodable, Sendable {
    case medium, high, xhigh
}

struct CROWorkflowPolicy: Decodable, Sendable {
    let mode: CROWorkflowMode
    let default_model: String
    let default_effort: String
    let max_effort: CROEffortCeiling
    let active_available: Bool
    let saved: Bool
    let managed: Bool
    let revision: String
}

extension CoreController {
    func croUsage(days: Int, project: String, session: String) throws -> CoreCROUsage? {
        try validateBinding()
        let bundled = profile.state.appending(path: "cro-observe")
        let standalone = profile.home.appending(path: ".local/share/cro-observe")
        let database = "observe.sqlite3"
        let folder = profile.usesDefaultDesktopProfile
            && FileManager.default.fileExists(atPath: standalone.appending(path: database).path)
            ? standalone : bundled
        let env = commandEnvironment()
        guard FileManager.default.fileExists(atPath: folder.appending(path: database).path),
              let python = RuntimeProvisioner(profileState: profile.state).tool("python3", environment: env)
        else { return nil }
        let helper = resources.appending(path: "cro-usage-preview.py")
        let data = try CoreIO.runPython(python, ["-I", "-B", helper.path, CoreIO.nativeDirectoryPath(folder),
                                               String(days), project, session],
                                        environment: env, working: profile.home, timeout: 12, action: "đọc usage CRO")
        return try CoreIO.decode(CoreCROUsage.self, from: data)
    }

    func croWorkflowPolicy() throws -> CROWorkflowPolicy? {
        try applyCROPolicy()
    }

    func setCROWorkflowMode(_ mode: CROWorkflowMode, expected: CROWorkflowPolicy) throws -> CROWorkflowPolicy {
        try changeCROPolicy(field: "mode", value: mode.rawValue, expected: expected)
    }

    func setCROEffortCeiling(_ effort: CROEffortCeiling, expected: CROWorkflowPolicy) throws -> CROWorkflowPolicy {
        try changeCROPolicy(field: "max_effort", value: effort.rawValue, expected: expected)
    }

    private func changeCROPolicy(field: String, value: String, expected: CROWorkflowPolicy) throws -> CROWorkflowPolicy {
        try mutating {
            let fd = try acquireLock(in: profile.state)
            defer { close(fd) }
            guard let confirmed = try applyCROPolicy(edit: [field, value, expected.revision]) else {
                throw CoreFailure.unsupportedTarget
            }
            guard (field == "mode" ? confirmed.mode.rawValue : confirmed.max_effort.rawValue) == value
            else { throw CoreFailure.inconsistentState }
            return confirmed
        }
    }

    private func applyCROPolicy(edit: [String] = []) throws -> CROWorkflowPolicy? {
        try validateBinding()
        let pointer = try currentPointer()
        let env = commandEnvironment()
        guard let active = pointer.active, pointer.pending == nil,
              let python = RuntimeProvisioner(profileState: profile.state).tool("python3", environment: env)
        else { return nil }
        let source = """
        import json, sys
        from pathlib import Path
        active, state, *edit = sys.argv[1:]
        state = Path(state).resolve(strict=True)
        release = state / "releases" / active
        if release.resolve(strict=True) != release:
            raise ValueError("unexpected Core release path")
        sys.path.insert(0, str(release))
        from sciric.cli import settings
        from sciric.codex import Codex, configuration
        from sciric.installer import release_pointer
        from sciric.lifecycle import START, document, external_components, read_hooks
        from sciric.registry import load_json

        def unavailable():
            print("{}")
            sys.exit()

        def require_current_release():
            pointer = release_pointer(state)
            if (pointer["active"] != active or pointer.get("pending") is not None
                    or (state / "native-transition.json").exists()):
                raise ValueError("the Core release changed or is being repaired")

        require_current_release()
        host = Codex()
        if "cro" in settings(state).get("disabled", []) or host.inspect()["cro"] != "ready":
            unavailable()
        pin = host.lock["cro"]
        market, = host._markets(pin)
        host.verify_tree("cro")
        tools = host._root(pin, market) / "tools"
        hooks_path = host.home / "hooks.json"
        hooks_input = read_hooks(hooks_path)
        hooks = document(hooks_input)
        external = "cro" in external_components(hooks)
        registration_path = state / "lifecycle/registration.json"
        registration = load_json(registration_path) if registration_path.is_file() else {}
        managed = "cro" in registration.get("components", [])
        home = Path.home().resolve(strict=True)
        if managed:
            root = state / "cro-observe"
            registered = any(
                isinstance(hook, dict) and hook.get("type") == "command"
                and hook.get("command") == registration.get("command")
                for event in START for entry in hooks.get("hooks", {}).get(event, [])
                if isinstance(entry, dict) and isinstance(entry.get("hooks"), list)
                for hook in entry["hooks"]
            )
            runtime = state / "lifecycle/cro/runtime.json"
            if (not registered or external or registration.get("home") != str(host.home)
                    or not runtime.is_file() or load_json(runtime).get("observe_state") != str(root)):
                unavailable()
        else:
            root = home / ".local/share/cro-observe"
            if (not external or (edit and state != (home / ".local/share/sciric-open-beta").resolve())
                    or host.home != (home / ".codex").resolve()
                    or not (root / "workflow-production/workflow-policy.json").is_file()):
                unavailable()

        sys.path.insert(0, str(tools))
        import cro_workflow as workflow
        folder = workflow.private_dir(root) / "workflow-production"
        try:
            folder = workflow.private_dir(folder)
        except FileNotFoundError:
            if not managed:
                raise
        path = folder / "workflow-policy.json"

        def can_activate(policy):
            if workflow.installed_restricted() or policy["worker"] is None:
                return False
            try:
                workflow.check_worker(policy)
            except (OSError, ValueError):
                return False
            return True

        def read_policy():
            try:
                data = workflow.read_regular(path, 16384, private=True)
            except FileNotFoundError:
                if not managed:
                    raise
                return workflow.default_policy(), False
            return workflow.validate_policy(workflow.decode(data)), True

        def revision(policy, saved):
            return workflow.digest(workflow.encode([active, market, str(folder), managed, saved, policy]))

        def require_revision(expected, policy, saved):
            if revision(policy, saved) != expected:
                print('{"changed":true}')
                sys.exit()

        if edit:
            field, value, expected = edit
            if field not in ("mode", "max_effort"):
                raise ValueError("unknown CRO setting")
            policy, saved = read_policy()
            require_revision(expected, policy, saved)
            if managed:
                folder.mkdir(mode=0o700, exist_ok=True)
                workflow.private_dir(folder)
            with workflow.worker_slot(folder) as acquired:
                if not acquired:
                    raise ValueError("CRO worker is running")
                policy, saved = read_policy()
                require_revision(expected, policy, saved)
                if field == "mode" and value == "active" and not can_activate(policy):
                    raise ValueError("active mode requires an approved worker in a supported installation")
                policy[field] = value
                workflow.validate_policy(policy)
                require_current_release()
                if configuration(host.home) != host.config or read_hooks(hooks_path) != hooks_input:
                    raise ValueError("Codex registrations changed while editing the policy")
                workflow.atomic_write(path, workflow.encode(policy))
        policy, saved = read_policy()
        keys = ("mode", "default_model", "default_effort", "max_effort")
        print(json.dumps({"policy": {key: policy[key] for key in keys} |
                          {"active_available": can_activate(policy), "saved": saved, "managed": managed,
                           "revision": revision(policy, saved)}}))
        """
        struct Reply: Decodable { let policy: CROWorkflowPolicy?; let changed: Bool? }
        let action = edit.isEmpty ? "đọc chính sách CRO" : "cập nhật chính sách CRO"
        let reply = try CoreIO.decode(Reply.self, from: CoreIO.runPython(
            python, ["-I", "-B", "-c", source, active, profile.statePath] + edit,
            environment: env, working: profile.home, timeout: 10, action: action
        ))
        if reply.changed == true { throw CoreFailure.staleCROPolicy }
        return reply.policy
    }
}

extension CoreController {
    /// Repair only an already selected release whose exact archive was checked by the Panel.
    /// The Core lock serializes the replacement with its installer.
    private func repairPinnedFiles(using archive: URL, python: URL, environment: [String: String]) throws {
        let recovery = """
        import ctypes, json, os, pathlib, secrets, shutil, stat, sys, zipfile
        archive, state, expected = sys.argv[1:]
        sys.path.insert(0, archive)
        from sciric.contracts import digest
        from sciric.installer import extract, release_pointer, verify
        from sciric.state import locked
        root = pathlib.Path(state)
        release = root / "releases" / expected
        launcher = root / "bin/sciric"

        def owner_dir(path):
            info = path.lstat()
            if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid():
                raise ValueError("unsafe repair directory")

        def owner_file(path):
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
                raise ValueError("unsafe repair file")

        def exchange(existing, staged):
            rename = ctypes.CDLL(None, use_errno=True).renamex_np
            rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
            if rename(os.fsencode(existing), os.fsencode(staged), 0x00000002):
                number = ctypes.get_errno()
                raise OSError(number, os.strerror(number))

        owner_dir(root)
        with locked(root):
            if release_pointer(root)["active"] != expected or digest(pathlib.Path(archive)) != expected:
                raise ValueError("selected release changed")
            owner_dir(root / "releases")
            release_needs_repair = not release.exists()
            if not release_needs_repair:
                owner_dir(release)
                with zipfile.ZipFile(archive) as package:
                    trusted = package.read("release-manifest.json")
                manifest = release / "release-manifest.json"
                try:
                    owner_file(manifest)
                    release_needs_repair = manifest.read_bytes() != trusted
                    if not release_needs_repair:
                        for name, checksum in json.loads(trusted).items():
                            item = release / name
                            if item.resolve(strict=True) != item or digest(item) != checksum:
                                release_needs_repair = True
                                break
                except (ValueError, OSError):
                    release_needs_repair = True

            launcher_needs_repair = not launcher.exists()
            if not launcher_needs_repair:
                owner_dir(launcher.parent)
                owner_file(launcher)
                launcher_needs_repair = (release_needs_repair or not os.access(launcher, os.X_OK)
                                         or digest(launcher) != digest(release / "bin/sciric"))
            if not release_needs_repair and not launcher_needs_repair:
                print("{}")
                sys.exit(0)

            backups = root / "panel-backups"
            backups.mkdir(mode=0o700, exist_ok=True)
            owner_dir(backups)
            recovery = backups / ("repaired-" + secrets.token_hex(12))
            recovery.mkdir(mode=0o700)
            fresh = recovery / "core.before"
            fresh.mkdir()
            extract(pathlib.Path(archive), fresh)
            verify(fresh)
            if launcher_needs_repair:
                launcher.parent.mkdir(mode=0o700, exist_ok=True)
                owner_dir(launcher.parent)
                if launcher.exists():
                    shutil.copyfile(launcher, recovery / "launcher.before")
                    (recovery / "launcher.before").chmod(0o600)
                repaired = recovery / "launcher.staged"
                shutil.copyfile(fresh / "bin/sciric", repaired)
                repaired.chmod(0o700)
            had_release = release.exists()
            if release_needs_repair:
                if had_release:
                    exchange(release, fresh)
                else:
                    os.replace(fresh, release)
            try:
                if launcher_needs_repair:
                    os.replace(repaired, launcher)
            except OSError:
                if release_needs_repair:
                    if had_release:
                        exchange(release, fresh)
                    else:
                        os.replace(release, fresh)
                raise
            if not release_needs_repair:
                shutil.rmtree(fresh)
            print("{}")
        """
        _ = try CoreIO.runPython(python, ["-I", "-B", "-c", recovery, archive.path, profile.statePath, Self.coreSHA256],
                           environment: environment, working: profile.home, timeout: 90, action: "sửa tệp Core")
    }
}
