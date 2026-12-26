import Foundation
import Security
import Darwin

struct CorePanelUpdate: Sendable {
    enum Relation: Sendable { case newer, same, older }

    let archive: URL
    let sha256: String
    let version: String
    let build: String
    let relation: Relation

    func verifyUnchanged() throws {
        guard try CoreIO.hash(archive) == sha256 else { throw Failure.changed }
    }

    enum Failure: LocalizedError, Equatable {
        case checksum, gatekeeper, installedUnsigned, publisher, package, changed, detach

        var errorDescription: String? {
            switch self {
            case .checksum: "Không xác minh được SHA-256 của DMG. Đặt tệp .dmg.sha256 đi kèm cùng thư mục."
            case .gatekeeper: "Gatekeeper chưa chấp nhận DMG hoặc ứng dụng bên trong."
            case .installedUnsigned: "Bản Panel hiện tại cần chữ ký Developer ID để đối chiếu nhà phát hành."
            case .publisher: "Không xác minh được DMG từ cùng nhà phát hành với Control Panel hiện tại."
            case .package: "Không đọc được bản Control Panel tương thích trong DMG."
            case .changed: "Tệp DMG đã thay đổi sau khi xác minh. Hãy chọn lại gói."
            case .detach: "macOS chưa tháo được ảnh đĩa kiểm tra. Tháo ảnh trong Finder trước khi thử lại."
            }
        }
    }

    static func inspect(_ file: URL, installedBundle: URL = Bundle.main.bundleURL) throws -> Self {
        let archive = file.resolvingSymlinksInPath()
        guard file.isFileURL, archive.pathExtension.lowercased() == "dmg",
              try archive.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw Failure.package }
        let sidecar = try checksumContents(archive.appendingPathExtension("sha256"))

        let folder = try CoreIO.privateDirectory(in: FileManager.default.temporaryDirectory, prefix: "sciric-panel-update")
        let copy = folder.appending(path: archive.lastPathComponent)
        let mount = folder.appending(path: "volume", directoryHint: .isDirectory)
        defer {
            if !isMounted(mount, in: folder) {
                try? FileManager.default.removeItem(at: copy)
                _ = rmdir(mount.path)
                _ = rmdir(folder.path)
            }
        }
        try stageArchive(archive, at: copy)
        let sha256 = try CoreIO.hash(copy)
        let expected = "\(sha256)  \(archive.lastPathComponent)\n"
        guard sidecar == expected else { throw Failure.checksum }

        try requireGatekeeper(copy, kind: "open", in: folder)
        _ = try command("/usr/bin/hdiutil", ["verify", copy.path], in: folder)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        let candidate: Identity
        do {
            _ = try command("/usr/bin/hdiutil",
                            ["attach", "-readonly", "-nobrowse", "-mountpoint", mount.path, copy.path],
                            in: folder)
            guard isMounted(mount, in: folder) else { throw Failure.package }
            let app = mount.appending(path: "SciRIC.app", directoryHint: .isDirectory)
            let appInfo = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard appInfo.isDirectory == true, appInfo.isSymbolicLink != true else { throw Failure.package }
            try requireContainedFiles(app)
            try requireGatekeeper(app, kind: "execute", in: folder)
            candidate = try identity(app)
        } catch {
            try detachIfMounted(mount, in: folder)
            throw error
        }
        try detachIfMounted(mount, in: folder)

        let installed: Identity
        do { installed = try identity(installedBundle) }
        catch { throw Failure.installedUnsigned }
        guard candidate.team == installed.team else { throw Failure.publisher }
        let relation = try compare(candidate.version, build: candidate.build, with: installed.version,
                                   installedBuild: installed.build)
        let verified = Self(archive: archive, sha256: sha256, version: candidate.version,
                            build: candidate.build, relation: relation)
        try verified.verifyUnchanged()
        return verified
    }

    private static func stageArchive(_ archive: URL, at copy: URL) throws {
        let source = open(archive.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard source >= 0 else { throw Failure.package }
        defer { close(source) }
        var info = stat()
        guard fstat(source, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0
        else { throw Failure.package }

        let destination = open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard destination >= 0 else { throw Failure.package }
        defer { close(destination) }
        guard fcopyfile(source, destination, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR)) == 0
        else { throw Failure.package }
    }

    private static func isMounted(_ volume: URL, in parent: URL) -> Bool {
        var mountInfo = stat()
        var parentInfo = stat()
        return stat(volume.path, &mountInfo) == 0 && stat(parent.path, &parentInfo) == 0
            && mountInfo.st_dev != parentInfo.st_dev
    }

    private static func detachIfMounted(_ mount: URL, in folder: URL) throws {
        guard isMounted(mount, in: folder) else { return }
        do { _ = try command("/usr/bin/hdiutil", ["detach", mount.path], in: folder) }
        catch { throw Failure.detach }
        guard !isMounted(mount, in: folder) else { throw Failure.detach }
    }

    private static func checksumContents(_ file: URL) throws -> String {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.checksum }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 4096,
              let data = try? handle.read(upToCount: 4097), data.count <= 4096,
              let text = String(data: data, encoding: .utf8) else { throw Failure.checksum }
        return text
    }

    private static func requireContainedFiles(_ app: URL) throws {
        var failed = false
        guard let entries = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                           errorHandler: { _, _ in failed = true; return false })
        else { throw Failure.package }
        for case let entry as URL in entries {
            guard try entry.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
            else { throw Failure.package }
        }
        if failed { throw Failure.package }
    }

    static func compare(_ candidate: String, build: String, with installed: String,
                        installedBuild: String) throws -> Relation {
        func components(_ version: String, count: ClosedRange<Int>) throws -> [Int] {
            let values = version.split(separator: ".", omittingEmptySubsequences: false)
            let numbers = values.compactMap { part -> Int? in
                guard part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return Int(part)
            }
            guard count.contains(values.count) && numbers.count == values.count else { throw Failure.package }
            return numbers + Array(repeating: 0, count: 3 - numbers.count)
        }
        let available = try components(candidate, count: 3...3) + components(build, count: 1...3)
        let current = try components(installed, count: 3...3) + components(installedBuild, count: 1...3)
        if available == current { return .same }
        return available.lexicographicallyPrecedes(current) ? .older : .newer
    }

    private struct Identity {
        let team: String
        let version: String
        let build: String
    }

    private static func identity(_ path: URL) throws -> Identity {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(path as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess
        else { throw Failure.publisher }
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
              let info = raw as? [String: Any],
              info[kSecCodeInfoIdentifier as String] as? String == "org.sciric.control-panel",
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let plist = info[kSecCodeInfoPList as String] as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String,
              let build = plist["CFBundleVersion"] as? String,
              plist["CFBundleIdentifier"] as? String == "org.sciric.control-panel"
        else { throw Failure.publisher }
        return Identity(team: team, version: version, build: build)
    }

    private static func requireGatekeeper(_ file: URL, kind: String, in folder: URL) throws {
        do {
            let status = try command("/usr/sbin/spctl", ["--status"], in: folder)
            guard String(decoding: status, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                == "assessments enabled" else { throw Failure.gatekeeper }
            var args = ["--assess", "--type", kind]
            if kind == "open" { args += ["--context", "context:primary-signature"] }
            _ = try command("/usr/sbin/spctl", args + [file.path], in: folder)
        } catch {
            throw Failure.gatekeeper
        }
    }

    private static func command(_ binary: String, _ args: [String], in folder: URL) throws -> Data {
        try CoreIO.run(URL(filePath: binary), args,
                       environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"],
                       working: folder, timeout: 90, action: "xác minh DMG")
    }
}
