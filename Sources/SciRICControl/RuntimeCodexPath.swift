import Darwin
import Foundation

/// Applies one supported, version-checked Codex configuration value after an explicit UI action.
/// Does not read session history or modify approvals, hook trust, login or unrelated keys.
struct RuntimeCodexPath: Sendable {
    let profile: CoreProfile

    private static let key = "shell_environment_policy.set.PATH"
    private var record: URL { profile.state.appendingPathComponent("panel-codex-path.json") }
    var hasReceipt: Bool { FileManager.default.fileExists(atPath: record.path) }
    var hasPortablePaths: Bool { !RuntimeProvisioner(profileState: profile.state).managedBins().isEmpty }

    private struct Receipt: Codable {
        let codexHome: String
        let before: String?
        let after: String
        var confirmed: Bool
    }

    private struct Snapshot {
        let user: String?
        let effective: String?
        let version: String?
        let overridden: Bool
    }

    func isLinked(environment: [String: String]) -> Bool {
        guard let receipt = try? existingReceipt(), let rpc = try? connect(environment),
              let observed = try? Self.snapshot(rpc, id: 2) else { return false }
        return observed.user == receipt.after && observed.effective == receipt.after && !observed.overridden
    }

    func link(environment: [String: String]) throws {
        guard hasPortablePaths else { throw RuntimeLinkError.noPaths }
        try locked {
            let rpc = try connect(environment)
            let before = try Self.snapshot(rpc, id: 2)
            guard !before.overridden, before.user == before.effective else { throw RuntimeLinkError.overridden }
            var receipt: Receipt
            if let existing = try existingReceipt() {
                if before.user == existing.after {
                    if !existing.confirmed {
                        receipt = existing
                        receipt.confirmed = true
                        try save(receipt)
                    }
                    return
                }
                guard before.user == existing.before else { throw RuntimeLinkError.changed }
                receipt = existing
                receipt.confirmed = false
            } else {
                let provisioner = RuntimeProvisioner(profileState: profile.state)
                let managed = provisioner.managedBins()
                let standard = provisioner.environment(base: ["HOME": profile.homePath])
                let fallback = (standard["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":")
                    .map(String.init).filter { !managed.contains($0) && !$0.contains(".app/Contents/Resources/codex-cli/") }
                    .joined(separator: ":")
                let ownerPath = before.user ?? fallback
                let prefix = managed.filter { !ownerPath.split(separator: ":", omittingEmptySubsequences: false).contains(Substring($0)) }
                guard !prefix.isEmpty else { return }
                guard prefix.allSatisfy({ !$0.contains(":") && !$0.contains("\n") }) else { throw RuntimeLinkError.unavailable }
                let updated = (prefix + (ownerPath.isEmpty ? [] : [ownerPath])).joined(separator: ":")
                receipt = Receipt(codexHome: profile.codexHomePath, before: before.user, after: updated, confirmed: false)
            }
            // The receipt allows retry or rollback if a process exits after the write but before its response.
            try save(receipt)
            try write(receipt.after, version: before.version, rpc: rpc, id: 3)
            let observed = try Self.snapshot(rpc, id: 4)
            guard observed.user == receipt.after && observed.effective == receipt.after else { throw RuntimeLinkError.overridden }
            receipt.confirmed = true
            try save(receipt)
        }
    }

    func unlink(environment: [String: String]) throws {
        guard hasReceipt else { return }
        try locked {
            guard let receipt = try existingReceipt() else { return }
            let rpc = try connect(environment)
            let before = try Self.snapshot(rpc, id: 2)
            if before.user == receipt.before {
                try FileManager.default.removeItem(at: record)
                return
            }
            guard before.user == receipt.after else { throw RuntimeLinkError.changed }
            guard before.effective == receipt.after, !before.overridden else { throw RuntimeLinkError.overridden }
            try write(receipt.before, version: before.version, rpc: rpc, id: 3)
            let after = try Self.snapshot(rpc, id: 4)
            guard after.user == receipt.before else { throw RuntimeLinkError.changed }
            try FileManager.default.removeItem(at: record)
        }
    }

    private func existingReceipt() throws -> Receipt? {
        if !hasReceipt { return nil }
        let flags = try record.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
        guard flags.isSymbolicLink == false, flags.isRegularFile == true, (flags.fileSize ?? 0) < 8192 else {
            throw RuntimeLinkError.changed
        }
        let result = try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: record))
        guard result.codexHome == profile.codexHomePath else { throw RuntimeLinkError.changed }
        return result
    }

    private func save(_ value: Receipt) throws {
        try JSONEncoder().encode(value).write(to: record, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: record.path)
    }

    private func locked(_ body: () throws -> Void) throws {
        let fd = open(profile.state.appendingPathComponent(".panel-native-path.lock").path, O_NOFOLLOW | O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { throw RuntimeLinkError.unavailable }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw RuntimeLinkError.busy }
        defer { _ = flock(fd, LOCK_UN) }
        try body()
    }

    private func connect(_ base: [String: String]) throws -> CoreHostProbe.RPC {
        let provisioner = RuntimeProvisioner(profileState: profile.state)
        var env = provisioner.environment(base: base)
        env["CODEX_HOME"] = profile.codexHomePath
        env["HOME"] = profile.homePath
        guard let cli = provisioner.tool("codex", environment: env) else { throw RuntimeLinkError.unavailable }
        let rpc = try CoreHostProbe.RPC(executable: cli, environment: env, directory: profile.home)
        try rpc.send(["id": 1, "method": "initialize",
                      "params": ["clientInfo": ["name": "sciric-control-panel.runtime", "version": CoreController.panelVersion]]])
        _ = try rpc.receive(1)
        try rpc.send(["method": "initialized", "params": [:]])
        return rpc
    }

    private static func snapshot(_ rpc: CoreHostProbe.RPC, id: Int) throws -> Snapshot {
        try rpc.send(["id": id, "method": "config/read", "params": ["includeLayers": true]])
        let result = try rpc.receive(id)
        func extract(_ config: Any?) -> String? {
            let main = config as? [String: Any]
            let policy = main?["shell_environment_policy"] as? [String: Any]
            let values = policy?["set"] as? [String: Any]
            return values?["PATH"] as? String
        }
        guard let layers = result["layers"] as? [[String: Any]] else { throw RuntimeLinkError.unavailable }
        let users = layers.filter { ($0["name"] as? [String: Any])?["type"] as? String == "user" }
        guard users.count <= 1 else { throw RuntimeLinkError.overridden }
        let user = users.first
        let covered = layers.contains {
            ($0["name"] as? [String: Any])?["type"] as? String != "user" && extract($0["config"]) != nil
        }
        return Snapshot(user: extract(user?["config"]), effective: extract(result["config"]),
                        version: user?["version"] as? String, overridden: covered)
    }

    private func write(_ value: String?, version: String?, rpc: CoreHostProbe.RPC, id: Int) throws {
        let config = profile.codexHome.appendingPathComponent("config.toml")
        let params: [String: Any] = [
            "keyPath": Self.key, "value": value as Any? ?? NSNull(), "mergeStrategy": "replace",
            "expectedVersion": version as Any? ?? NSNull(), "filePath": config.path,
        ]
        try rpc.send(["id": id, "method": "config/value/write", "params": params])
        let result = try rpc.receive(id)
        guard result["status"] as? String == "ok" else { throw RuntimeLinkError.overridden }
    }
}

private enum RuntimeLinkError: LocalizedError {
    case noPaths, unavailable, busy, overridden, changed
    var errorDescription: String? {
        switch self {
        case .noPaths: "Không có runtime riêng của SciRIC cần kết nối với Codex."
        case .unavailable: "Codex CLI chưa hỗ trợ kết nối đường dẫn trong hồ sơ này."
        case .busy: "Đang có thao tác cấu hình công cụ khác."
        case .overridden: "Quy tắc của Codex hoặc cấu hình hồ sơ khác đang quản lý đường dẫn công cụ."
        case .changed: "Đường dẫn đã thay đổi kể từ khi SciRIC kết nối. SciRIC giữ nguyên cấu hình hiện tại."
        }
    }
}
