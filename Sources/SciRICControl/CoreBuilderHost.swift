import CryptoKit
import Darwin
import Foundation

struct CoreNativeTurnUsage: Codable, Sendable {
    struct Breakdown: Codable, Sendable {
        let inputTokens: Int64
        let cachedInputTokens: Int64
        let outputTokens: Int64
        let reasoningOutputTokens: Int64
        let totalTokens: Int64

        var consistent: Bool {
            inputTokens >= cachedInputTokens && cachedInputTokens >= 0
                && outputTokens >= reasoningOutputTokens && reasoningOutputTokens >= 0
                && totalTokens >= max(inputTokens, outputTokens)
        }
    }

    struct Totals: Codable, Sendable { let total: Breakdown }

    let threadId: String
    let turnId: String
    let tokenUsage: Totals
}

struct CoreBuilderLaunch: Sendable {
    let request: BuilderRequest
    let profile: CoreProfile
    let environment: [String: String]
    let decision: CoreExecutionPolicy.Decision
    let receiptPath: URL
    let release: String
    let ceeState: URL
}

struct CoreBuilderHostReceipt: Codable, Sendable {
    enum Status: String, Codable, Sendable {
        case starting, reserving, reserved, submitting, running, interrupted, finished, failed, uncertain
    }
    enum Failure: String, Codable, Sendable {
        case usageLimit, native
    }

    let requestSHA: String
    let release: String
    let workspace: String
    let codexHome: String
    let decision: CoreExecutionPolicy.Decision
    var status: Status
    var thread: String?
    var turn: String?
    var nativeModel: String?
    var nativeEffort: String?
    var handoff: String?
    var usage: CoreNativeTurnUsage.Breakdown?
    var failure: Failure?
    var submissionID: String?
    var supersededTurn: String?
    var accountBinding: String?

    func canResume(_ status: BuilderRequest.Status) -> Bool {
        guard thread != nil, handoff != nil else { return false }
        if self.status == .reserved { return status == .pending }
        guard turn != nil,
              self.status == .finished || self.status == .failed || self.status == .interrupted else { return false }
        return [.blocked, .failed, .pending].contains(status)
    }

    mutating func update(from turn: [String: Any]) {
        status = switch turn["status"] as? String {
        case "completed": .finished
        case "interrupted": .interrupted
        case "failed": .failed
        case "inProgress": .running
        default: .uncertain
        }
        if status == .failed {
            let error = turn["error"] as? [String: Any]
            failure = error?["codexErrorInfo"] as? String == "usageLimitExceeded" ? .usageLimit : .native
        }
    }
}

actor CoreBuilderHost {
    private struct Reservation: Decodable {
        struct Handoff: Decodable {
            let action: String
            let handoff_id: String
        }
        struct Result: Decodable { let status: String }

        let module: String
        let handoff: Handoff?
        let result: Result
    }
    private var rpc: CoreHostProbe.RPC?
    private var lease: FileHandle?
    private var job: CoreBuilderHostReceipt?
    private let request: BuilderRequest
    private let receiptPath: URL

    init(request: BuilderRequest, receiptPath: URL) {
        self.request = request
        self.receiptPath = receiptPath
    }

    func start(_ launch: CoreBuilderLaunch, resuming: Bool = false) throws -> CoreBuilderHostReceipt {
        guard job == nil, launch.request.file == request.file, launch.request.status == request.status,
              launch.request.sha256 == request.sha256,
              launch.receiptPath == receiptPath,
              try CoreIO.hash(request.file) == request.sha256,
              launch.profile.usesDefaultCodexHome,
              let executable = launch.profile.codexDesktopExecutable else { throw CoreFailure.unsupportedTarget }
        let directory = request.file.deletingLastPathComponent()
        let workspace = CoreIO.nativeDirectoryPath(directory)
        let exclusive = try Self.lockReceipt(receiptPath)
        defer { if lease == nil { try? exclusive.close() } }
        let previous = try readReceipt()
        if resuming {
            guard let previous, previous.canResume(request.status),
                  previous.release == launch.release, previous.codexHome == launch.profile.codexHomePath,
                  previous.workspace == workspace else { throw CoreFailure.unsupportedTarget }
        } else {
            guard previous == nil, request.status == .prepared else { throw CoreFailure.busy }
        }
        let native = try CoreHostProbe.RPC(executable: executable, environment: launch.environment, directory: directory)
        try native.initialize()
        let accountBinding = try Self.readAccountBinding(native)
        if let previous {
            try Self.verifyAccountBinding(previous, current: accountBinding, native: native)
        }
        let allowed = try CoreHostProbe.executionEfforts(native)
        guard allowed.contains(launch.decision.effort) else { throw CoreExecutionPolicy.Failure.host }
        let config = try native.request(20, "config/read", ["includeLayers": false, "cwd": workspace])
        let settings = config["config"] as? [String: Any]
        if let sandbox = settings?["sandbox_mode"] as? String, sandbox != "workspace-write" {
            throw CoreFailure.unsupportedTarget
        }
        let discovered = try native.request(21, "skills/list", ["cwds": [workspace], "forceReload": true])
        let skillName = "cee:cee-build-" + request.kind.rawValue
        let cache = launch.profile.codexHome.appending(path: "plugins/cache").resolvingSymlinksInPath().path + "/"
        let matches = (discovered["data"] as? [[String: Any]] ?? [])
            .flatMap { $0["skills"] as? [[String: Any]] ?? [] }
            .compactMap { item -> String? in
                guard item["enabled"] as? Bool == true, item["name"] as? String == skillName,
                      let file = item["path"] as? String,
                      URL(filePath: file).resolvingSymlinksInPath().path.hasPrefix(cache)
                else { return nil }
                return file
            }
        guard let skill = Set(matches).first, Set(matches).count == 1 else { throw CoreFailure.unsupportedTarget }
        var receipt = CoreBuilderHostReceipt(requestSHA: request.sha256, release: launch.release,
                                             workspace: workspace, codexHome: launch.profile.codexHomePath,
                                             decision: launch.decision, status: .starting)
        receipt.accountBinding = accountBinding
        let clientID = request.file.deletingPathExtension().lastPathComponent + "-" + UUID().uuidString.lowercased()
        receipt.submissionID = clientID
        receipt.supersededTurn = previous?.turn ?? previous?.supersededTurn
        if previous == nil { try CoreIO.writePrivate(JSONEncoder().encode(receipt), to: receiptPath) }
        var attemptedReservation = false
        var attemptedSubmission = false
        do {
            var setup: [String: Any] = [
                "cwd": workspace, "approvalPolicy": "never",
                "sandbox": "workspace-write", "model": launch.decision.model,
                "config": ["model_reasoning_effort": launch.decision.effort.rawValue],
            ]
            if let thread = previous?.thread {
                try verifyThread(native, id: thread, workspace: workspace)
                let turns = try Self.turns(native, thread: thread, limit: 1)
                if let expected = receipt.supersededTurn {
                    guard let last = turns.first, last["id"] as? String == expected,
                          ["completed", "failed", "interrupted"].contains(last["status"] as? String ?? "")
                    else { throw CoreFailure.busy }
                } else if !turns.isEmpty {
                    throw CoreFailure.busy
                }
                setup["threadId"] = thread
                setup["excludeTurns"] = true
            } else {
                setup["ephemeral"] = false
            }
            let response = try native.request(22, resuming ? "thread/resume" : "thread/start", setup)
            guard let thread = response["thread"] as? [String: Any],
                  let identity = thread["id"] as? String,
                  previous?.thread == nil || previous?.thread == identity,
                  let recordedCWD = thread["cwd"] as? String,
                  CoreIO.nativeDirectoryPath(URL(filePath: recordedCWD)) == workspace,
                  response["model"] as? String == launch.decision.model,
                  response["reasoningEffort"] as? String == launch.decision.effort.rawValue,
                  response["approvalPolicy"] as? String == "never",
                  let sandbox = response["sandbox"] as? [String: Any],
                  sandbox["type"] as? String == "workspaceWrite"
            else { throw CoreFailure.inconsistentState }
            guard try Self.readAccountBinding(native) == accountBinding else { throw CoreFailure.builderAccount }
            receipt.thread = identity
            receipt.nativeModel = launch.decision.model
            receipt.nativeEffort = launch.decision.effort.rawValue
            let runs = CoreIO.nativeDirectoryPath(launch.profile.state.appending(path: "runs"))
            let registry = CoreIO.nativeDirectoryPath(launch.ceeState)
            let writable = Set((sandbox["writableRoots"] as? [String] ?? []).map {
                CoreIO.nativeDirectoryPath(URL(filePath: $0))
            })
            let journal = CoreIO.nativeDirectoryPath(receiptPath.deletingLastPathComponent())
            guard runs.hasPrefix(workspace + "/"), registry.hasPrefix(workspace + "/"),
                  workspace != journal, !journal.hasPrefix(workspace + "/"), !workspace.hasPrefix(journal + "/"),
                  writable.allSatisfy({ $0 == workspace || $0.hasPrefix(workspace + "/") })
            else { throw CoreFailure.unsupportedTarget }
            let launcher = launch.profile.state.appending(path: "bin/sciric")
            let env = launch.environment
            guard let python = RuntimeProvisioner(profileState: launch.profile.state).tool("python3", environment: env),
                  try CoreIO.hash(request.file) == request.sha256 else { throw CoreFailure.inconsistentState }
            func runCore(_ flags: [String]) throws -> Data {
                try CoreIO.runPython(python, ["-I", "-B", launcher.path, "run", request.file.path] + flags,
                                     environment: env, working: directory, timeout: 30,
                                     action: "reserve SciRIC Builder handoff")
            }
            let hasReservation = previous?.status == .reserved
            if !hasReservation {
                receipt.status = .reserving
                try persist(receipt)
                attemptedReservation = true
            }
            if let previous, !hasReservation, request.status == .pending {
                let inspection = try runCore([])
                let bridge = try Self.interruptedDelivery(inspection, previous: previous, request: request)
                let local = try CoreIO.privateDirectory(in: receiptPath.deletingLastPathComponent(), prefix: ".resume")
                defer { try? FileManager.default.removeItem(at: local) }
                let delivery = local.appending(path: "checkpoint.json")
                try CoreIO.writePrivate(bridge, to: delivery)
                let parked = try CoreIO.decode(Reservation.self, from: runCore(["--result", delivery.path]))
                guard parked.result.status == "blocked", parked.handoff?.action == "inspect"
                else { throw CoreFailure.busy }
            }
            let action = hasReservation ? "inspect" : (resuming ? "resume" : "execute")
            let reservation = try CoreIO.decode(Reservation.self, from: runCore(action == "resume" ? ["--resume"] : []))
            guard reservation.result.status == "pending", reservation.module == "builder-" + request.kind.rawValue,
                  let handoff = reservation.handoff, handoff.action == action,
                  handoff.handoff_id.range(of: "^[a-f0-9]{48}$", options: .regularExpression) != nil,
                  hasReservation == (handoff.handoff_id == previous?.handoff)
            else { throw CoreFailure.busy }
            receipt.handoff = handoff.handoff_id
            receipt.status = .reserved
            try persist(receipt)
            let task = receipt.supersededTurn != nil
                ? "Continue the existing CEE Builder checkpoint in this thread. Reuse the work and evidence that passed. Do not begin a new Builder run."
                : "Execute the SciRIC TaskRequest in this workspace using the selected CEE Builder skill."
            let instruction = """
            \(task)
            Request: \(request.file.path)
            SHA-256: \(request.sha256)
            The Panel has already verified the active handoff \(handoff.handoff_id) for this request.
            Use this handoff directly. Do not acquire it again or start a different task.
            SCIRIC_STATE: \(launch.profile.statePath)
            CODEX_HOME: \(launch.profile.codexHomePath)
            SCIRIC_CEE_STATE: \(registry)
            Use the installed SciRIC entrypoint, bind execution and results to that exact request,
            and follow the native CEE orchestration, independent review, testing, and release gates.
            Record the result with sciric run REQUEST --result DELIVERY using the given handoff.
            Keep operations and generated artifacts within this workspace. Preserve the project
            language. Do not publish or change production registrations. Checkpoint any blocked work.
            """
            receipt.status = .submitting
            guard try Self.readAccountBinding(native) == accountBinding else { throw CoreFailure.builderAccount }
            try persist(receipt)
            attemptedSubmission = true
            let started = try native.request(23, "turn/start", [
                "threadId": identity, "clientUserMessageId": clientID,
                "model": launch.decision.model, "effort": launch.decision.effort.rawValue,
                "input": [
                    ["type": "skill", "name": skillName, "path": skill],
                    ["type": "text", "text": instruction],
                ],
            ])
            guard let turn = started["turn"] as? [String: Any], let identifier = turn["id"] as? String
            else { throw CoreFailure.inconsistentState }
            receipt.turn = identifier
            receipt.status = .running
            try persist(receipt)
            rpc = native
            lease = exclusive
            return receipt
        } catch {
            if attemptedSubmission {
                receipt.status = .uncertain
                try? persist(receipt)
            } else if receipt.handoff != nil {
                receipt.status = .reserved
                try? persist(receipt)
            } else if attemptedReservation || previous == nil {
                receipt.status = attemptedReservation ? .reserving : .failed
                try? persist(receipt)
            } else if let previous {
                try? persist(previous)
            }
            throw error
        }
    }

    func poll() throws -> CoreBuilderHostReceipt? {
        guard var receipt = job, receipt.status == .running, let turn = receipt.turn, let rpc
        else { return job }
        var terminalObserved = false
        defer { if terminalObserved { finish() } }
        do {
            let terminal = try rpc.terminal(for: turn)
            if let usage = rpc.tokenUsage, usage.threadId == receipt.thread, usage.turnId == turn,
               usage.tokenUsage.total.consistent {
                receipt.usage = usage.tokenUsage.total
            }
            if let result = terminal {
                terminalObserved = true
                guard try Self.readAccountBinding(rpc) == receipt.accountBinding else {
                    throw CoreFailure.builderAccount
                }
                receipt.update(from: result)
                try persist(receipt)
            } else if let usage = receipt.usage, usage.totalTokens != job?.usage?.totalTokens {
                guard try Self.readAccountBinding(rpc) == receipt.accountBinding else {
                    throw CoreFailure.builderAccount
                }
                try persist(receipt)
            }
        } catch {
            terminalObserved = true
            if let saved = job { receipt = saved }
            receipt.status = .uncertain
            try persist(receipt)
            if error as? CoreFailure == .builderAccount { throw error }
        }
        return receipt
    }

    func interrupt() throws {
        guard let rpc, let job, job.status == .running, let thread = job.thread, let turn = job.turn else {
            throw CoreFailure.unavailable
        }
        guard try Self.readAccountBinding(rpc) == job.accountBinding else { throw CoreFailure.builderAccount }
        _ = try rpc.request(24, "turn/interrupt", ["threadId": thread, "turnId": turn])
    }

    func readReceipt() throws -> CoreBuilderHostReceipt? {
        var info = stat()
        if lstat(receiptPath.path, &info) != 0, errno == ENOENT { return nil }
        let receipt = try CoreIO.readPrivate(CoreBuilderHostReceipt.self, from: receiptPath)
        guard receipt.requestSHA == request.sha256 else { throw CoreFailure.inconsistentState }
        return receipt
    }

    func reconcile(profile: CoreProfile, release: String, environment: [String: String]) throws -> CoreBuilderHostReceipt? {
        guard var receipt = try readReceipt() else { return nil }
        let workspace = request.file.deletingLastPathComponent()
        let location = CoreIO.nativeDirectoryPath(workspace)
        func matches(_ candidate: CoreBuilderHostReceipt) -> Bool {
            candidate.release == release && candidate.codexHome == profile.codexHomePath && candidate.workspace == location
        }
        guard matches(receipt) else { throw CoreFailure.inconsistentState }
        let exclusive: FileHandle
        do {
            exclusive = try Self.lockReceipt(receiptPath)
        } catch CoreFailure.busy {
            return receipt
        }
        defer { try? exclusive.close() }
        guard let latest = try readReceipt(), matches(latest) else { throw CoreFailure.inconsistentState }
        receipt = latest
        guard [.starting, .submitting, .running, .uncertain].contains(receipt.status),
              profile.usesDefaultCodexHome, let executable = profile.codexDesktopExecutable,
              let thread = receipt.thread else { return receipt }
        let native = try CoreHostProbe.RPC(executable: executable, environment: environment, directory: workspace)
        try native.initialize()
        let accountBinding = try Self.readAccountBinding(native)
        try Self.verifyAccountBinding(receipt, current: accountBinding, native: native)
        try verifyThread(native, id: thread, workspace: receipt.workspace)
        let clientID = receipt.submissionID ?? request.file.deletingPathExtension().lastPathComponent
        let observed = try Self.turns(native, thread: thread, limit: 40).filter {
            if let target = receipt.turn { return $0["id"] as? String == target }
            return $0["clientTurnId"] as? String == clientID
        }
        if observed.count == 1, let turn = observed.first, let identity = turn["id"] as? String {
            receipt.turn = identity
            receipt.update(from: turn)
        } else {
            receipt.status = .uncertain
        }
        guard try Self.readAccountBinding(native) == accountBinding else { throw CoreFailure.builderAccount }
        try persist(receipt)
        return receipt
    }

    static func accountBinding(from result: [String: Any]) throws -> String {
        func identifier(_ value: Any?) -> String? {
            guard let text = value as? String, !text.isEmpty, text.utf8.count <= 512 else { return nil }
            return text
        }
        guard let user = identifier(result["userId"]),
              let account = result["account"] as? [String: Any],
              let type = identifier(account["type"]) else { throw CoreFailure.builderAccount }
        guard let routing = result["workspaceRouting"] as? [String: Any],
              let workspace = identifier(routing["chatgptAccountId"]),
              let origin = identifier(routing["backendOrigin"]),
              let policy = identifier(routing["accountRoutingOverride"])
        else { throw CoreFailure.builderAccount }
        let data = try JSONEncoder().encode([user, type, workspace, origin, policy])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func readAccountBinding(_ native: CoreHostProbe.RPC) throws -> String {
        try accountBinding(from: native.request(19, "account/read", ["refreshToken": false]))
    }

    private static func verifyAccountBinding(_ receipt: CoreBuilderHostReceipt, current: String,
                                             native: CoreHostProbe.RPC) throws {
        if let expected = receipt.accountBinding {
            guard expected == current else { throw CoreFailure.builderAccount }
            return
        }
        guard let thread = receipt.thread else { throw CoreFailure.builderAccount }
        // Legacy receipts have no account identity. Ask Codex to confirm thread ownership.
        for archived in [false, true] {
            let result = try native.request(18, "thread/list", [
                "archived": archived, "cwd": receipt.workspace, "currentAccountOnly": true,
                "includedThreadIds": [thread], "limit": 1, "modelProviders": [], "useStateDbOnly": true,
                "sourceKinds": ["cli", "vscode", "appServer"],
            ])
            if let matches = result["data"] as? [[String: Any]], matches.count == 1,
               matches[0]["id"] as? String == thread, let location = matches[0]["cwd"] as? String,
               CoreIO.nativeDirectoryPath(URL(filePath: location)) == receipt.workspace,
               matches[0]["ephemeral"] as? Bool == false {
                return
            }
        }
        throw CoreFailure.builderAccount
    }

    static func interruptedDelivery(_ inspection: Data, previous: CoreBuilderHostReceipt,
                                    request: BuilderRequest) throws -> Data {
        guard previous.status != .reserved, previous.canResume(.pending), previous.requestSHA == request.sha256,
              let checkpoint = previous.handoff, let document = try JSONSerialization.jsonObject(with: inspection) as? [String: Any],
              document["module"] as? String == "builder-" + request.kind.rawValue,
              let handoff = document["handoff"] as? [String: Any],
              handoff["action"] as? String == "inspect", handoff["handoff_id"] as? String == checkpoint,
              let recorded = handoff["workspace"] as? String,
              CoreIO.nativeDirectoryPath(URL(filePath: recorded)) == previous.workspace,
              var result = document["result"] as? [String: Any],
              result["id"] as? String == request.file.deletingPathExtension().lastPathComponent,
              result["status"] as? String == "pending", let evidence = result["evidence"] as? [String]
        else { throw CoreFailure.inconsistentState }
        result["status"] = "blocked"
        result["evidence"] = evidence + ["Panel verified a terminal Codex turn (\(previous.status.rawValue)) with an undelivered Core handoff."]
        return try JSONSerialization.data(withJSONObject: ["handoff_id": checkpoint, "result": result])
    }

    private static func turns(_ host: CoreHostProbe.RPC, thread: String, limit: Int) throws -> [[String: Any]] {
        let result = try host.request(3, "thread/turns/list", [
            "threadId": thread, "itemsView": "notLoaded", "limit": limit, "sortDirection": "desc",
        ])
        guard let list = result["data"] as? [[String: Any]] else { throw CoreFailure.inconsistentState }
        return list
    }

    private func verifyThread(_ host: CoreHostProbe.RPC, id: String, workspace: String) throws {
        let result = try host.request(2, "thread/read", ["threadId": id, "includeTurns": false])
        guard let thread = result["thread"] as? [String: Any], thread["id"] as? String == id,
              let location = thread["cwd"] as? String,
              CoreIO.nativeDirectoryPath(URL(filePath: location)) == workspace
        else { throw CoreFailure.inconsistentState }
    }

    static func lockReceipt(_ receipt: URL) throws -> FileHandle {
        let gate = receipt.deletingPathExtension().appendingPathExtension("lock")
        let fd = open(gate.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CoreFailure.inconsistentState }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0
        else { throw CoreFailure.inconsistentState }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CoreFailure.busy }
        return file
    }

    private func finish() {
        rpc = nil
        try? lease?.close()
        lease = nil
    }

    private func persist(_ receipt: CoreBuilderHostReceipt) throws {
        try CoreIO.replacePrivate(JSONEncoder().encode(receipt), at: receiptPath)
        job = receipt
    }
}
