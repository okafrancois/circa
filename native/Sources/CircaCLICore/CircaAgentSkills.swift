import CLIControlCore
import Foundation

/// Local-only installation. The socket never accepts file destinations or agent instructions.
enum CircaAgentSkills {
    static let names = ["circa-browser", "circa-qa", "circa-mcp"]

    static func run(agent: String?, environment: [String: String],
                    executable: URL? = Bundle.main.executableURL,
                    home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> CLIControlJSONValue {
        guard let executable else { throw CircaCLIClientError.localFailure("Cannot locate the bundled CLI.") }
        let source = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/AgentSkills", isDirectory: true)
        let files = try names.map { name -> (String, Data) in
            let url = source.appendingPathComponent(name + "/SKILL.md")
            guard let data = try? Data(contentsOf: url), data.starts(with: Data("---\nname: \(name)\n".utf8)) else {
                throw CircaCLIClientError.localFailure("Missing bundled agent skills. Use the circa executable inside Circa.app.")
            }
            return (name, data)
        }
        let skills = CLIControlJSONValue.array(names.map(CLIControlJSONValue.string))
        guard let agent else { return ["skills": skills, "path": .string(source.path)] }
        let config: URL
        switch agent {
        case "codex":
            if let path = environment["CODEX_HOME"], !path.isEmpty {
                guard path.hasPrefix("/") else { throw CircaCLIClientError.localFailure("CODEX_HOME must be absolute.") }
                config = URL(fileURLWithPath: path, isDirectory: true)
            } else { config = home.appendingPathComponent(".codex") }
        case "claude": config = home.appendingPathComponent(".claude")
        case "agents": config = home.appendingPathComponent(".agents")
        default: throw CircaCLIClientError.localFailure("Choose codex, claude or agents.")
        }
        let directory = config.appendingPathComponent("skills", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var added: [CLIControlJSONValue] = [], skipped: [CLIControlJSONValue] = []
        for (name, data) in files {
            let destination = directory.appendingPathComponent(name, isDirectory: true)
            // Prepare on the same volume, then move into place without replacing an existing entry.
            let stage = directory.appendingPathComponent(".circa-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: stage) }
            try data.write(to: stage.appendingPathComponent("SKILL.md"), options: .withoutOverwriting)
            do {
                try fm.moveItem(at: stage, to: destination)
                added.append(.string(name))
            } catch CocoaError.fileWriteFileExists {
                skipped.append(.string(name))
            }
        }
        return ["path": .string(directory.path), "installed": .array(added), "skipped": .array(skipped)]
    }
}
