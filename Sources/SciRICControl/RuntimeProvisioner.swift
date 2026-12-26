import CryptoKit
import Darwin
import Foundation

/// Resolves a Finder-launched toolchain and installs missing portable runtimes in the selected Core state.
/// These runtimes are downloaded from their publishers; they are never copied from a developer cache.
struct RuntimeProvisioner: Sendable {
    let profileState: URL

    static let codexURL = URL(string: "https://chatgpt.com/download/")!
    static let gitToolsURL = URL(string: "https://developer.apple.com/documentation/xcode/installing-the-command-line-tools/")!
    static let libreOfficeURL = URL(string: "https://www.libreoffice.org/download/download-libreoffice/")!
    static let popplerURL = URL(string: "https://poppler.freedesktop.org/")!
    static let homebrewInstallerURL = URL(string: "https://github.com/Homebrew/brew/releases/latest")!

    private struct Package: Sendable {
        let id: String
        let version: String
        let url: URL
        let sha256: String
        let bytes: Int
        let executables: [String]
        var archive: Bool { url.pathExtension == "gz" }
        var folder: String { "\(id)-\(version)" }
    }
    private struct Receipt: Codable {
        let archive: String
        let executables: [String: String]
    }

    // Maintainers must verify both upstream provenance and the complete file before updating these pins.
    private static let python = Package(
        id: "python", version: "3.14.11-20261215",
        url: URL(string: "https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.14.11%2B20261215-aarch64-apple-darwin-install_only.tar.gz")!,
        sha256: "1484d8e95022ead98930a7adb668a33f318c23e99ac148b416d8b9c31f37fcd9",
        bytes: 24_283_713, executables: ["python3", "python3.14"]
    )
    private static let codex = Package(
        id: "codex", version: "0.166.0",
        url: URL(string: "https://github.com/openai/codex/releases/download/rust-v0.166.0/codex-aarch64-apple-darwin.tar.gz")!,
        sha256: "c48824462fc57681eafb0925d97b11b589010475613904f570b42fea53e240d5",
        bytes: 107_610_108, executables: ["codex"]
    )
    private static let node = Package(
        id: "node", version: "24.24.0",
        url: URL(string: "https://nodejs.org/dist/v24.24.0/node-v24.24.0-darwin-arm64.tar.gz")!,
        sha256: "a729e07b7a04780eaf657544ab0a6d6c25a64a06f835cbc4caf50d9fe4126e14",
        bytes: 53_188_409, executables: ["node", "npm"]
    )
    private static let ffmpeg = Package(
        id: "ffmpeg", version: "6.0",
        url: URL(string: "https://github.com/eugeneware/ffmpeg-static/releases/download/b6.0/ffmpeg-darwin-arm64")!,
        sha256: "a90e3db6a3fd35f6074b013f948b1aa45b31c6375489d39e572bea3f18336584",
        bytes: 45_568_216, executables: ["ffmpeg"]
    )
    private static let ffprobe = Package(
        id: "ffprobe", version: "6.0",
        url: URL(string: "https://github.com/eugeneware/ffmpeg-static/releases/download/b6.0/ffprobe-darwin-arm64")!,
        sha256: "bb2db6f5d8cef919da12fbf592119a987202a8c060a886f3cab091f9cab90b64",
        bytes: 45_528_808, executables: ["ffprobe"]
    )
    private static let packages = [python, node, ffmpeg, ffprobe, codex]
    private static let essential = ["codex", "python3", "node", "npm", "ffmpeg", "ffprobe"]
    private var directory: URL { profileState.appendingPathComponent("panel-runtimes", isDirectory: true) }

    func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        let owner = FileManager.default.homeDirectoryForCurrentUser
        let applications = ["/Applications", owner.appendingPathComponent("Applications").path]
        let cli = applications.flatMap { directory in
            ["ChatGPT.app", "Codex.app"].map {
                "\(directory)/\($0)/Contents/Resources/codex-cli/bin"
            }
        }
        let office = applications.map { "\($0)/LibreOffice.app/Contents/MacOS" }
        let conventional = ["/opt/homebrew/bin", "/opt/homebrew/opt/python@3.14/bin", "/usr/local/bin"] + office
        let managed = managedBins()
        var env = base
        env["HOME"] = base["HOME"] ?? owner.path
        let runtimeRoot = directory.resolvingSymlinksInPath().path + "/"
        let inherited = (base["PATH"] ?? "").split(separator: ":").map(String.init)
            .filter {
                $0.hasPrefix("/") && !$0.contains(".app/Contents/Resources/codex-cli/") &&
                    !URL(fileURLWithPath: $0).resolvingSymlinksInPath().path.hasPrefix(runtimeRoot)
            }
        var seen = Set<String>()
        env["PATH"] = (managed + inherited + conventional + cli + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .filter { seen.insert($0).inserted }.joined(separator: ":")
        return env
    }

    func managedBins() -> [String] {
        Self.packages.compactMap { package -> String? in
            let base = directory.appendingPathComponent(package.folder)
            guard verifiedBin(package, at: base) else { return nil }
            return base.appendingPathComponent("bin").path
        }
    }

    private func verifiedBin(_ package: Package, at base: URL) -> Bool {
        let marker = base.appendingPathComponent("runtime-receipt.json")
        guard Self.ownerDirectory(base),
              let metadata = try? marker.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              metadata.isRegularFile == true, metadata.isSymbolicLink == false,
              let size = metadata.fileSize, (1...8_192).contains(size),
              let data = try? Data(contentsOf: marker),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.archive == package.sha256,
              Set(receipt.executables.keys) == Set(package.executables) else { return false }
        return package.executables.allSatisfy { executable in
            guard let file = Self.resolvedExecutable(executable, at: base) else { return false }
            return (try? Self.sha256(file)) == receipt.executables[executable]
        }
    }

    private static func ownerDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
    }

    private static func resolvedExecutable(_ name: String, at base: URL) -> URL? {
        let file = base.appendingPathComponent("bin").appendingPathComponent(name).resolvingSymlinksInPath()
        guard file.path.hasPrefix(base.resolvingSymlinksInPath().path + "/"),
              FileManager.default.isExecutableFile(atPath: file.path) else { return nil }
        return file
    }

    func tool(_ name: String, environment: [String: String]) -> URL? {
        guard (Self.essential + ["git", "soffice", "pdftoppm", "pdftotext"]).contains(name) else { return nil }
        let paths = (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
        for path in paths {
            let folder = URL(fileURLWithPath: String(path), isDirectory: true)
            let names = name == "python3" ? ["python3.14", "python3"] : [name]
            for candidate in names {
                let file = folder.appendingPathComponent(candidate)
                guard FileManager.default.isExecutableFile(atPath: file.path) else { continue }
                if name == "python3" {
                    // /usr/bin/python3 is a CLT installation shim on an unprovisioned Mac.
                    guard file.path != "/usr/bin/python3",
                          let version = try? Self.run(file.path, ["-I", "--version"], environment: environment,
                                                        timeout: 5, capturesOutput: true),
                          version.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Python 3.14.") else { continue }
                }
                if name == "git" && file.path == "/usr/bin/git" {
                    guard (try? Self.run("/usr/bin/xcode-select", ["-p"], environment: environment, timeout: 3,
                                         capturesOutput: true)) != nil else { continue }
                }
                if name == "codex" && file.resolvingSymlinksInPath().pathComponents.contains(where: { $0.hasSuffix(".app") }) {
                    continue
                }
                return file
            }
        }
        return nil
    }

    func missingTools(environment: [String: String]) -> [String] {
        Self.essential.filter { tool($0, environment: environment) == nil }
    }

    func optionalTools(environment: [String: String]) -> [String] {
        ["git", "soffice", "pdftoppm", "pdftotext"].filter { tool($0, environment: environment) == nil }
    }

    static func downloadBytes(missing: [String]) -> Int {
        let names = Set(missing)
        return packages.filter { !names.isDisjoint(with: $0.executables) }.reduce(0) { $0 + $1.bytes }
    }

    /// Opens the Apple-provided installation dialog after a user gesture.
    static func requestGitToolsInstall() throws {
        _ = try run("/usr/bin/xcode-select", ["--install"], environment: ProcessInfo.processInfo.environment,
                    timeout: 12, capturesOutput: false)
    }

    func installPoppler(environment base: [String: String]) async throws {
        let env = environment(base: base).merging([
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1",
            "HOMEBREW_NO_ANALYTICS": "1",
        ], uniquingKeysWith: { _, local in local })
        guard let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { throw RuntimeProvisionError.missing(["Homebrew.pkg"]) }
        let work = Task.detached(priority: .utility) {
            _ = try Self.run(brew, ["install", "poppler"], environment: env, timeout: 900, capturesOutput: false)
        }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        let missing = ["pdftoppm", "pdftotext"].filter { tool($0, environment: env) == nil }
        guard missing.isEmpty else { throw RuntimeProvisionError.missing(missing) }
    }

    enum Progress: Sendable {
        case download(name: String, version: String, bytes: Int64)
        case verify(name: String)
    }

    func prepare(environment base: [String: String], progress: @escaping @Sendable (Progress) -> Void) async throws
        -> [String: String] {
        let work = Task.detached(priority: .utility) { [self] in
            try prepareSync(base: base, progress: progress)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private func prepareSync(base: [String: String], progress: @Sendable (Progress) -> Void) throws -> [String: String] {
        let fm = FileManager.default
        var env = environment(base: base)
        if missingTools(environment: env).isEmpty { return env }

        #if arch(arm64)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: NSNumber(value: 0o700)])
        var attributes = stat()
        guard lstat(directory.path, &attributes) == 0, (attributes.st_mode & S_IFMT) == S_IFDIR,
              attributes.st_uid == getuid(), (attributes.st_mode & 0o077) == 0 else {
            throw RuntimeProvisionError.unsafeDirectory
        }
        let lock = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_NOFOLLOW | O_RDWR, 0o600)
        guard lock >= 0 else { throw RuntimeProvisionError.unsafeDirectory }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw RuntimeProvisionError.busy }
        defer { _ = flock(lock, LOCK_UN) }

        env = environment(base: base)
        let missing = Set(missingTools(environment: env))
        let needed = Self.packages.filter { !missing.isDisjoint(with: $0.executables) }
        let available = (try? fm.attributesOfFileSystem(forPath: directory.path)[.systemFreeSize] as? NSNumber)?.intValue ?? 0
        if available < max(needed.reduce(0) { $0 + $1.bytes } * 4, 100_000_000) {
            throw RuntimeProvisionError.space
        }
        for package in needed {
            try Task.checkCancellation()
            let target = directory.appendingPathComponent(package.folder, isDirectory: true)
            let occupied = fm.fileExists(atPath: target.path)
            if occupied, !Self.ownerDirectory(target) { throw RuntimeProvisionError.existing(package.id) }
            let staged = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: staged, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: NSNumber(value: 0o700)])
            var mayRemoveStage = true
            defer { if mayRemoveStage { try? fm.removeItem(at: staged) } }
            let download = staged.appendingPathComponent("download")
            let payload = staged.appendingPathComponent("payload")
            try fm.createDirectory(at: payload, withIntermediateDirectories: false)
            progress(.download(name: package.id, version: package.version, bytes: Int64(package.bytes)))
            _ = try Self.run("/usr/bin/curl",
                             ["--disable", "--fail", "--silent", "--show-error", "--location",
                              "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "20",
                              "--max-time", "300", "--max-filesize", String(package.bytes),
                              "--output", download.path, package.url.absoluteString],
                             environment: env, timeout: 310, capturesOutput: false)
            let bytes = (try fm.attributesOfItem(atPath: download.path)[.size] as? NSNumber)?.intValue
            guard bytes == package.bytes, try Self.sha256(download) == package.sha256 else {
                throw RuntimeProvisionError.checksum(package.id)
            }
            progress(.verify(name: package.id))
            if package.id == "codex" {
                _ = try Self.run("/usr/bin/tar", ["-xzf", download.path, "-C", payload.path],
                                 environment: env, timeout: 90, capturesOutput: false)
                let bin = payload.appendingPathComponent("bin")
                try fm.createDirectory(at: bin, withIntermediateDirectories: false)
                try fm.moveItem(at: payload.appendingPathComponent("codex-aarch64-apple-darwin"),
                                to: bin.appendingPathComponent("codex"))
            } else if package.archive {
                _ = try Self.run("/usr/bin/tar", ["-xzf", download.path, "-C", payload.path, "--strip-components", "1"],
                                 environment: env, timeout: 90, capturesOutput: false)
            } else {
                let bin = payload.appendingPathComponent("bin")
                try fm.createDirectory(at: bin, withIntermediateDirectories: false)
                let executable = bin.appendingPathComponent(package.id)
                try fm.moveItem(at: download, to: executable)
                try fm.setAttributes([.posixPermissions: NSNumber(value: 0o700)], ofItemAtPath: executable.path)
            }
            guard package.executables.allSatisfy({
                fm.isExecutableFile(atPath: payload.appendingPathComponent("bin/\($0)").path)
            }) else { throw RuntimeProvisionError.incomplete(package.id) }
            let bin = payload.appendingPathComponent("bin")
            let candidateEnvironment = env.merging(["PATH": bin.path + ":" + (env["PATH"] ?? "")]) { _, value in value }
            for executable in package.executables {
                let option = ["ffmpeg", "ffprobe"].contains(executable) ? "-version" : "--version"
                _ = try Self.run(bin.appendingPathComponent(executable).path, [option],
                                 environment: candidateEnvironment, timeout: 20, capturesOutput: false)
            }
            var executables: [String: String] = [:]
            for name in package.executables {
                guard let file = Self.resolvedExecutable(name, at: payload) else {
                    throw RuntimeProvisionError.incomplete(package.id)
                }
                executables[name] = try Self.sha256(file)
            }
            let receipt = Receipt(archive: package.sha256, executables: executables)
            try JSONEncoder().encode(receipt).write(to: payload.appendingPathComponent("runtime-receipt.json"), options: .atomic)
            try Task.checkCancellation()
            if occupied {
                guard renamex_np(payload.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                    throw RuntimeProvisionError.existing(package.id)
                }
                let prior = directory.appendingPathComponent(".retained-\(package.folder)-\(UUID().uuidString)")
                do { try fm.moveItem(at: payload, to: prior) }
                catch {
                    mayRemoveStage = renamex_np(payload.path, target.path, UInt32(RENAME_SWAP)) == 0
                    throw error
                }
            } else {
                try fm.moveItem(at: payload, to: target)
            }
            env = environment(base: base)
        }
        #endif
        let remaining = missingTools(environment: env)
        guard remaining.isEmpty else { throw RuntimeProvisionError.missing(remaining) }
        return env
    }

    private static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func run(_ executable: String, _ args: [String], environment: [String: String],
                            timeout: TimeInterval, capturesOutput: Bool) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        // Honor the selected toolchain. Never hand a downloaded program arbitrary inherited variables.
        let safeKeys = ["PATH", "HOME", "TMPDIR", "LANG", "LC_ALL", "DEVELOPER_DIR",
                        "HOMEBREW_NO_AUTO_UPDATE", "HOMEBREW_NO_INSTALL_CLEANUP", "HOMEBREW_NO_ANALYTICS"]
        process.environment = environment.filter { safeKeys.contains($0.key) }
        process.standardOutput = capturesOutput ? output : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while process.isRunning {
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime > deadline {
                process.terminate()
                let grace = ProcessInfo.processInfo.systemUptime + 1
                while process.isRunning && ProcessInfo.processInfo.systemUptime < grace { Thread.sleep(forTimeInterval: 0.02) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                try Task.checkCancellation()
                throw RuntimeProvisionError.command(URL(fileURLWithPath: executable).lastPathComponent)
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard process.terminationStatus == 0 else {
            throw RuntimeProvisionError.command(URL(fileURLWithPath: executable).lastPathComponent)
        }
        return capturesOutput ? String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) : ""
    }
}

enum RuntimeProvisionError: LocalizedError {
    case missing([String]), unsafeDirectory, busy, space, existing(String), checksum(String), incomplete(String), command(String)

    var errorDescription: String? {
        switch self {
        case .missing(let names): "Cần bổ sung công cụ trên Mac này · \(names.joined(separator: ", "))"
        case .unsafeDirectory: "Thư mục runtime phải thuộc tài khoản đang dùng và chỉ tài khoản này truy cập."
        case .busy: "Một lần thiết lập runtime khác đang chạy. Hãy đợi rồi thử lại."
        case .space: "Không đủ dung lượng trống để chuẩn bị runtime."
        case .existing(let name): "Runtime \(name) đã có nhưng thiếu công cụ. Kiểm tra bản hiện có trước khi cài lại."
        case .checksum(let name): "Dung lượng hoặc SHA-256 của \(name) không khớp nguồn đã ghim."
        case .incomplete(let name): "Gói \(name) thiếu công cụ thực thi."
        case .command(let name): "Bước \(name) không hoàn tất. Kiểm tra kết nối, quyền và thử lại."
        }
    }
}
