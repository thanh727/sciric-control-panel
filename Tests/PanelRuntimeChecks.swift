import Foundation

@main
struct PanelRuntimeChecks {
    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 7 else {
            throw CheckFailure.arguments
        }
        let profile = CoreProfile(
            label: "open-beta-smoke", home: URL(filePath: args[1]),
            codexHome: URL(filePath: args[2]), state: URL(filePath: args[3])
        )
        let resources = URL(filePath: args[4])
        let core = CoreController(profile: profile, resources: resources)
        let initial = try await core.snapshot()
        let cli = URL(filePath: args[5]).deletingLastPathComponent()
        let backends = CoreHostProbe.inspect(profile, resources: resources, path: [cli])
        guard initial.phase == .installed, initial.version == CoreController.coreVersion,
              initial.activeHash == CoreController.coreSHA256,
              initial.groups.count == 5, initial.groups.map(\.installedCount).reduce(0, +) == 26,
              backends.count == 2,
              backends.allSatisfy({ $0.enabledEntries == 26 && $0.duplicateEntries == 0 }),
              profile.codexDesktopExecutable?.standardizedFileURL == URL(filePath: args[6]).standardizedFileURL
        else { throw CheckFailure.runtime }
        print("Core \(initial.version ?? "missing"), 5 groups, 26 capabilities in both native backends")
        for section in PanelSection.allCases {
            print("Section \(section.rawValue)")
        }
    }

    enum CheckFailure: Error {
        case arguments, runtime
    }
}
