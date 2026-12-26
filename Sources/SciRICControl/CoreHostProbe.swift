import Darwin
import Foundation

struct CoreNativeBackend: Sendable {
    let name: String
    let executable: URL
    let enabledEntries: Int?
    let duplicateEntries: Int?
    let trustedHooks: Int?
    let reviewHooks: Int?
}

enum CoreHostProbe {
    static func executionEfforts(_ profile: CoreProfile, environment: [String: String]) throws -> Set<CROExecutionEffort> {
        guard profile.usesDefaultCodexHome, let executable = profile.codexDesktopExecutable else { return [] }
        let app = try RPC(executable: executable, environment: environment, directory: profile.home)
        try app.initialize()
        return try executionEfforts(app)
    }

    static func executionEfforts(_ app: RPC) throws -> Set<CROExecutionEffort> {
        let account = try app.request(2, "account/read", ["refreshToken": false])
        guard account["account"] is [String: Any] else { return [] }
        var cursor: String?
        var visited: Set<String> = []
        repeat {
            var arguments: [String: Any] = ["includeHidden": false, "limit": 100]
            if let cursor { arguments["cursor"] = cursor }
            let result = try app.request(3 + visited.count, "model/list", arguments)
            let data = result["data"] as? [[String: Any]] ?? []
            if let model = data.first(where: { ($0["model"] as? String) == CoreExecutionPolicy.allowedModel }) {
                let efforts = model["supportedReasoningEfforts"] as? [[String: Any]] ?? []
                return Set(efforts.compactMap { ($0["reasoningEffort"] as? String).flatMap(CROExecutionEffort.init(rawValue:)) })
            }
            cursor = result["nextCursor"] as? String
            if let cursor, !visited.insert(cursor).inserted { break }
        } while cursor != nil && visited.count < 8
        return []
    }

    static func accountUsage(_ profile: CoreProfile, environment: [String: String]) throws -> CoreCodexAccountUsage? {
        guard profile.usesDefaultDesktopProfile, let executable = profile.codexDesktopExecutable else { return nil }
        let app = try RPC(executable: executable, environment: environment, directory: profile.home)
        try app.initialize()
        let account = try app.request(2, "account/read", ["refreshToken": false])
        guard account["account"] is [String: Any] else { return nil }
        let rateLimits = try app.request(3, "account/rateLimits/read", [:])
        return try CoreIO.decode(CoreCodexAccountUsage.self, from: JSONSerialization.data(withJSONObject: rateLimits))
    }

    static func inspect(_ profile: CoreProfile, resources: URL, path: [URL]) -> [CoreNativeBackend] {
        let fm = FileManager.default
        let desktop = profile.codexDesktopExecutable
        let cli = path.map { $0.appendingPathComponent("codex") }.first { candidate in
            guard fm.isExecutableFile(atPath: candidate.path) else { return false }
            return !candidate.pathComponents.contains(where: { $0.hasSuffix(".app") })
                && !candidate.resolvingSymlinksInPath().pathComponents.contains(where: { $0.hasSuffix(".app") })
        }
        let catalog = resources.appendingPathComponent("open-beta-capabilities.json")
        let expected = (try? readCatalog(catalog)) ?? []
        let location = profile.codexHome.appendingPathComponent("plugins/cache").resolvingSymlinksInPath()
        let normalizedState = profile.statePath
        let environment = [
            "HOME": profile.homePath,
            "CODEX_HOME": profile.codexHomePath,
            "SCIRIC_STATE": profile.statePath,
            "PATH": path.map(\.path).joined(separator: ":"),
            "TERM": "dumb",
        ]
        let candidates = [("CLI", cli), ("Desktop", desktop)]
        return candidates.compactMap { name, executable in
            guard let executable, fm.isExecutableFile(atPath: executable.path) else { return nil }
            let failure = CoreNativeBackend(name: name, executable: executable, enabledEntries: nil,
                                            duplicateEntries: nil, trustedHooks: nil, reviewHooks: nil)
            guard !expected.isEmpty else { return failure }
            do {
                let app = try RPC(executable: executable, environment: environment, directory: profile.home)
                try app.initialize()
                try app.send(["id": 2, "method": "skills/list",
                              "params": ["cwds": [profile.homePath], "forceReload": true]])
                let skills = try app.receive(2)
                let entries = (skills["data"] as? [[String: Any]] ?? [])
                    .flatMap { $0["skills"] as? [[String: Any]] ?? [] }
                var active: [String: Set<String>] = [:]
                for item in entries {
                    guard item["enabled"] as? Bool == true, let skill = item["name"] as? String,
                          expected.contains(skill), let file = item["path"] as? String else { continue }
                    let resolved = URL(fileURLWithPath: file).resolvingSymlinksInPath().path
                    guard resolved.hasPrefix(location.path + "/") else { continue }
                    active[skill, default: []].insert(resolved)
                }
                try app.send(["id": 3, "method": "hooks/list", "params": ["cwd": profile.homePath]])
                let hookResponse = try? app.receive(3)
                let hooks = (hookResponse?["data"] as? [[String: Any]] ?? [])
                    .flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
                let coreHooks = hooks.filter { hook in
                    let command = (hook["command"] ?? hook["displayCommand"]) as? String ?? ""
                    return command.contains(normalizedState) && command.contains("/bin/sciric") &&
                        command.contains("runtime lifecycle hook")
                }
                let trusted = coreHooks.count(where: {
                    $0["enabled"] as? Bool == true && $0["trustStatus"] as? String == "trusted"
                })
                let review = coreHooks.count(where: {
                    $0["enabled"] as? Bool == true && $0["trustStatus"] as? String == "untrusted"
                })
                return CoreNativeBackend(name: name, executable: executable, enabledEntries: active.count,
                                         duplicateEntries: active.values.count(where: { $0.count > 1 }),
                                         trustedHooks: hookResponse == nil ? nil : trusted,
                                         reviewHooks: hookResponse == nil ? nil : review)
            } catch {
                return failure
            }
        }
    }

    private static func readCatalog(_ url: URL) throws -> Set<String> {
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let rows = catalog?["capabilities"] as? [[String: String]] ?? []
        return Set(rows.compactMap { $0["entrypoint"]?.dropFirst().description })
    }

    final class RPC {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        var buffer = Data()
        private var pendingTerminals: [[String: Any]] = []
        private(set) var tokenUsage: CoreNativeTurnUsage?

        init(executable: URL, environment: [String: String], directory: URL) throws {
            process.executableURL = executable
            process.arguments = ["app-server", "--disable", "remote_plugin", "--disable", "plugin_discovery_prefetch"]
            process.environment = environment
            process.currentDirectoryURL = directory
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        }

        deinit {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            try? output.fileHandleForReading.close()
        }

        func initialize() throws {
            _ = try request(1, "initialize", [
                "clientInfo": ["name": "sciric-control-panel", "version": CoreController.panelVersion],
                "capabilities": ["experimentalApi": true],
            ])
            try send(["method": "initialized", "params": [:]])
        }

        func request(_ id: Int, _ method: String, _ arguments: [String: Any]) throws -> [String: Any] {
            try send(["id": id, "method": method, "params": arguments])
            return try receive(id)
        }

        func send(_ message: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: message) + Data([10])
            try input.fileHandleForWriting.write(contentsOf: data)
        }

        func receive(_ id: Int) throws -> [String: Any] {
            let deadline = DispatchTime.now().uptimeNanoseconds + 12_000_000_000
            while let message = try nextMessage(until: deadline) {
                if message["method"] == nil, message["id"] as? Int == id {
                    if let failure = message["error"] as? [String: Any],
                       failure["code"] as? Int == -32600,
                       let reason = failure["message"] as? String,
                       reason.hasPrefix("thread "), reason.hasSuffix(" already has an active writer") {
                        throw CoreFailure.nativeThreadBusy
                    }
                    guard let result = message["result"] as? [String: Any] else { throw ProbeError.unavailable }
                    return result
                }
                if message["method"] as? String == "turn/completed", pendingTerminals.count < 16 {
                    pendingTerminals.append(message)
                }
            }
            throw ProbeError.unavailable
        }

        func terminal(for turn: String) throws -> [String: Any]? {
            func completed(_ message: [String: Any]) -> [String: Any]? {
                guard message["method"] as? String == "turn/completed",
                      let params = message["params"] as? [String: Any],
                      let observed = params["turn"] as? [String: Any], observed["id"] as? String == turn
                else { return nil }
                return observed
            }
            if let index = pendingTerminals.firstIndex(where: { completed($0) != nil }) {
                return completed(pendingTerminals.remove(at: index))
            }
            let deadline = DispatchTime.now().uptimeNanoseconds + 700_000_000
            while let message = try nextMessage(until: deadline) {
                if let turn = completed(message) { return turn }
            }
            return nil
        }

        private func nextMessage(until deadline: UInt64) throws -> [String: Any]? {
            let stream = output.fileHandleForReading
            var fd = pollfd(fd: stream.fileDescriptor, events: Int16(POLLIN), revents: 0)
            while DispatchTime.now().uptimeNanoseconds < deadline && buffer.count < 4 * 1024 * 1024 {
                if let end = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<end])
                    buffer.removeSubrange(...end)
                    guard let message = try JSONSerialization.jsonObject(with: line) as? [String: Any]
                    else { throw ProbeError.unavailable }
                    if let id = message["id"], let method = message["method"] as? String {
                        try rejectUnattendedRequest(method, id: id)
                        continue
                    }
                    if message["method"] as? String == "thread/tokenUsage/updated",
                       let params = message["params"] as? [String: Any], let encoded = try? JSONSerialization.data(withJSONObject: params) {
                        tokenUsage = try? CoreIO.decode(CoreNativeTurnUsage.self, from: encoded)
                    }
                    return message
                }
                guard poll(&fd, 1, 150) >= 0 else { throw ProbeError.unavailable }
                if fd.revents != 0 {
                    let read = stream.availableData
                    guard !read.isEmpty else { throw ProbeError.unavailable }
                    buffer.append(read)
                }
            }
            guard buffer.count < 4 * 1024 * 1024 else { throw ProbeError.unavailable }
            return nil
        }

        private func rejectUnattendedRequest(_ method: String, id: Any) throws {
            let result: [String: Any]
            switch method {
            case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
                result = ["decision": "decline"]
            case "item/permissions/requestApproval":
                result = ["permissions": [String: Any](), "scope": "turn"]
            case "mcpServer/elicitation/request":
                result = ["action": "decline"]
            default:
                try send(["id": id, "error": ["code": -32601, "message": "No interactive client for this request"]])
                return
            }
            try send(["id": id, "result": result])
        }
    }

    private enum ProbeError: Error { case unavailable }
}
