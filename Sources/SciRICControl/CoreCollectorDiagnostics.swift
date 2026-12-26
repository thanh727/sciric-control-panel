import Darwin
import Foundation

enum CoreCollector: String, CaseIterable, Identifiable, Sendable {
    case cro, cee

    var id: String { rawValue }
    var filename: String { "org.local.\(rawValue)-observe.plist" }

    func definition(in home: URL) -> URL {
        home.appending(path: "Library/LaunchAgents/" + filename)
    }
}

struct CoreCollectorDiagnostic: Identifiable, Equatable, Sendable {
    enum Status: String, Sendable {
        case configured, missingExecutable, missingScript, invalidDefinition

    }

    let collector: CoreCollector
    let status: Status
    var id: String { collector.id }
    var needsAttention: Bool { status != .configured }

    static func inspect(home: URL) -> [Self] {
        let directories = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW
        let account = open(home.resolvingSymlinksInPath().path, directories)
        guard account >= 0 else { return [] }
        defer { close(account) }
        let library = openat(account, "Library", directories)
        guard library >= 0 else { return [] }
        defer { close(library) }
        let agents = openat(library, "LaunchAgents", directories)
        guard agents >= 0 else { return [] }
        defer { close(agents) }
        return CoreCollector.allCases.compactMap { collector in
            let invalid = Self(collector: collector, status: .invalidDefinition)
            let fd = openat(agents, collector.filename, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { return errno == ENOENT ? nil : invalid }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
                  info.st_uid == getuid(), (1...65_536).contains(info.st_size),
                  let data = try? handle.read(upToCount: 65_537), data.count == info.st_size,
                  let agent = try? PropertyListDecoder().decode(Definition.self, from: data),
                  agent.Label == "org.local.\(collector.rawValue)-observe" else {
                return invalid
            }
            return Self(collector: collector, status: agent.status(for: collector))
        }
    }

    private struct Definition: Decodable {
        let Label: String
        let Program: String?
        let ProgramArguments: [String]?

        func status(for collector: CoreCollector) -> Status {
            let arguments = ProgramArguments ?? []
            guard let executable = Program ?? arguments.first, executable.hasPrefix("/") else {
                return .invalidDefinition
            }
            guard Self.runnable(executable) else { return .missingExecutable }

            // The native CEE LaunchAgent uses sandbox-exec -p POLICY PYTHON -m cee.
            if collector == .cee, executable == "/usr/bin/sandbox-exec" {
                guard arguments.count > 3, arguments[1] == "-p", arguments[3].hasPrefix("/") else {
                    return .invalidDefinition
                }
                guard Self.runnable(arguments[3]) else { return .missingExecutable }
            }

            let script = collector == .cro ? "cro_observe.py" : "runtime_cee004.py"
            if let path = arguments.first(where: {
                $0.hasPrefix("/") && URL(filePath: $0).lastPathComponent == script
            }) {
                let attributes = try? URL(filePath: path).resourceValues(forKeys: [.isRegularFileKey])
                if attributes?.isRegularFile != true { return .missingScript }
            }
            return .configured
        }

        private static func runnable(_ path: String) -> Bool {
            let binary = URL(filePath: path).resolvingSymlinksInPath()
            return (try? binary.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true &&
                FileManager.default.isExecutableFile(atPath: path)
        }
    }
}
