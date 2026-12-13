import CLIControlCore
import Foundation

/// Process exit codes of the `circa` command.
public enum CircaCLIExitCode {
    /// Success.
    public static let success: Int32 = 0
    /// The command reached Circa and failed (bad ref, timeout, refused URL, RPC error).
    public static let failure: Int32 = 1
    /// Usage error or no connection (bad flags, Circa not running, control disabled, peer denied).
    public static let unavailable: Int32 = 2
}

/// Flags accepted before or after any subcommand.
public struct CircaCLIGlobalOptions: Sendable, Equatable {
    public static let defaultTimeout: Double = 30
    public static let timeoutRange: ClosedRange<Double> = 1...600

    public var socket: String?
    public var dataDir: String?
    public var json = false
    public var timeout: Double = CircaCLIGlobalOptions.defaultTimeout
    public var tab: String?
    public var space: String?
    /// Session that claims and guards tabs, from `--session` or `$CIRCA_SESSION`.
    public var session: String?
    /// Whether `session` came from `--session` rather than the environment.
    public var sessionIsExplicit = false

    public init() {}
}

/// How the result of a command is presented.
public enum CircaCLIOutputKind: Sendable, Equatable {
    case status
    case methods
    case inventory(CircaCLIInventory)
    case opened
    case action
    case pageText
    case snapshot
    case eval
    case screenshotTiles(String)
    case screenshot(outputPath: String?, rawBase64: Bool)
    case call
    case pdf(String)
    case predicate
    case upload([String])
    case trace(String)
    case mcp(actions: Bool, tabs: [String])
    case stream
}

public enum CircaCLIInventory: String, Sendable, Equatable {
    case spaces, windows, tabs, sessions
}

/// A fully parsed command: one RPC method with its parameters.
public struct CircaCLIInvocation: Sendable, Equatable {
    public var options: CircaCLIGlobalOptions
    public var command: String
    public var method: String
    public var params: [String: CLIControlJSONValue]
    public var output: CircaCLIOutputKind

    public init(options: CircaCLIGlobalOptions, command: String, method: String,
                params: [String: CLIControlJSONValue], output: CircaCLIOutputKind) {
        self.options = options
        self.command = command
        self.method = method
        self.params = params
        self.output = output
    }
}

public enum CircaCLIParseResult: Sendable, Equatable {
    case help(String)
    case version
    case run(CircaCLIInvocation)
}

public struct CircaCLIUsageError: Error, Sendable, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Pure argument parser except for the injected reader used by `--stdin` and `call -`.
public enum CircaCLIParser {
    /// Methods whose results hold page-derived data, titles and URLs included: `call` frames them.
    public static let pageContentMethods = Set(CLIControlCatalog.catalog.filter(\.pageData).map(\.name))
    public static let sessionEnvironmentKey = "CIRCA_SESSION"
    public static let sessionMethods = Set(CLIControlCatalog.catalog.filter { $0.properties["session"] != nil }.map(\.name))

    static let globalValueFlags: Set<String> = ["--socket", "--data-dir", "--timeout", "--tab", "--space", "--session"]
    static let commandValueFlags: Set<String> = [
        "--tabs", "--confirm", "--name", "--origin", "--ttl", "--window", "--search", "--state", "--params", "-p", "--selector", "--text", "--ms", "--max-chars", "--max-elements",
        "--x", "--y", "--target", "--width", "--viewport", "-o",
    ]
    static let commandBoolFlags: Set<String> = [
        "--temporary", "--persistent", "--allow-actions", "--strict", "--diff", "--network", "--details", "--downloads", "--console", "--network-idle", "--click", "--read-only",
        "--foreground", "--no-wait", "--stdin", "--load", "-i", "--all", "--full-page", "--tiles", "--no-await", "--raw-base64", "--force",
    ]
    static let aliases: [String: String] = [
        "--output": "-o", "--interactive": "-i", "--activate": "--foreground", "--param": "-p",
    ]

    public static let modifierNames: [String: String] = [
        "alt": "alt", "option": "alt", "opt": "alt",
        "ctrl": "ctrl", "control": "ctrl",
        "meta": "meta", "cmd": "meta", "command": "meta",
        "shift": "shift",
    ]

    public static func parse(_ arguments: [String], environment: [String: String] = [:],
                             standardInput: () -> Data = { FileHandle.standardInput.readData(ofLength: CLIControlMaxRequestBytes + 1) })
        throws -> CircaCLIParseResult {
        var options = CircaCLIGlobalOptions()
        var positionals: [String] = []
        var values: [String: [String]] = [:]
        var switches: Set<String> = []
        var wantsHelp = false
        var wantsVersion = false

        var index = 0
        var optionsEnded = false
        while index < arguments.count {
            let token = arguments[index]
            index += 1
            if optionsEnded || !looksLikeFlag(token) {
                positionals.append(token)
                continue
            }
            if token == "--" { optionsEnded = true; continue }
            var name = token
            var inlineValue: String?
            if token.hasPrefix("--"), let equals = token.firstIndex(of: "=") {
                name = String(token[..<equals])
                inlineValue = String(token[token.index(after: equals)...])
            }
            name = aliases[name] ?? name
            switch name {
            case "-h", "--help": wantsHelp = true; continue
            case "--version": wantsVersion = true; continue
            case "--json": options.json = true; continue
            default: break
            }
            let takesValue = globalValueFlags.contains(name) || commandValueFlags.contains(name)
            if !takesValue {
                guard commandBoolFlags.contains(name) else { throw CircaCLIUsageError("unknown option '\(token)'") }
                guard inlineValue == nil else { throw CircaCLIUsageError("option '\(name)' takes no value") }
                switches.insert(name)
                continue
            }
            let value: String
            if let inlineValue {
                value = inlineValue
            } else {
                guard index < arguments.count else { throw CircaCLIUsageError("option '\(name)' needs a value") }
                value = arguments[index]
                index += 1
            }
            switch name {
            case "--socket": options.socket = try nonEmpty(value, name)
            case "--data-dir": options.dataDir = try nonEmpty(value, name)
            case "--tab": options.tab = try nonEmpty(value, name)
            case "--space": options.space = try nonEmpty(value, name)
            case "--session":
                options.session = try sessionName(value, source: "--session")
                options.sessionIsExplicit = true
            case "--timeout":
                guard let seconds = Double(value), seconds.isFinite, CircaCLIGlobalOptions.timeoutRange.contains(seconds) else {
                    throw CircaCLIUsageError("--timeout must be a number of seconds between 1 and 600")
                }
                options.timeout = seconds
            default: values[name, default: []].append(value)
            }
        }

        if options.session == nil, let value = environment[sessionEnvironmentKey], !value.isEmpty {
            options.session = try sessionName(value, source: "$" + sessionEnvironmentKey)
        }
        if wantsHelp || positionals.first == "help" {
            let topic = positionals.first == "help" ? Array(positionals.dropFirst()) : positionals
            return .help(help(topic))
        }
        if wantsVersion { return .version }
        guard let command = positionals.first else {
            throw CircaCLIUsageError("missing command")
        }
        if command == "completion" {
            guard positionals.count == 2, values.isEmpty, switches.isEmpty else { throw CircaCLIUsageError("completion needs zsh, bash or fish") }
            return .help(try completion(positionals[1]))
        }
        let arguments = CommandArguments(command: command, positionals: Array(positionals.dropFirst()),
                                         values: values, switches: switches, options: options)
        return .run(try arguments.invocation(standardInput: standardInput))
    }

    static func looksLikeFlag(_ token: String) -> Bool {
        guard token.hasPrefix("-"), token != "-" else { return false }
        // Negative numbers are values, not flags.
        if let second = token.dropFirst().first, second.isNumber || second == "." { return false }
        return true
    }

    static func nonEmpty(_ value: String, _ flag: String) throws -> String {
        guard !value.isEmpty else { throw CircaCLIUsageError("option '\(flag)' needs a non-empty value") }
        return value
    }

    /// 1 to 64 ASCII letters, digits, `.`, `_` or `-`, as Circa requires.
    public static func sessionName(_ value: String, source: String) throws -> String {
        let allowed = value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || ".-_".unicodeScalars.contains(scalar))
        }
        guard !value.isEmpty, value.utf8.count <= 64, allowed else {
            throw CircaCLIUsageError("\(source) must be 1 to 64 characters among A-Z, a-z, 0-9, '.', '_' and '-'")
        }
        return value
    }

    /// A tab, window or Space ID. Circa's IDs are opaque strings (UUIDs), always sent as strings.
    public static func identifier(_ value: String) -> CLIControlJSONValue { .string(value) }

    /// `@e7` (or `@f1e2` inside a frame) targets a snapshot ref, anything else is a CSS selector.
    public static func target(_ value: String) -> (key: String, value: CLIControlJSONValue) {
        value.hasPrefix("@") ? ("ref", .string(value)) : ("selector", .string(value))
    }

    /// Splits `Meta+Shift+k` into the key and its canonical modifier names.
    public static func parseKeyChord(_ chord: String) throws -> (key: String, modifiers: [String]) {
        guard !chord.isEmpty else { throw CircaCLIUsageError("press needs a key") }
        var text = chord
        var key: String
        if text == "+" { return ("+", []) }
        if text.hasSuffix("++") {
            key = "+"
            text.removeLast(2)
        } else {
            let parts = text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
            key = parts.last ?? ""
            text = parts.dropLast().joined(separator: "+")
        }
        guard !key.isEmpty else { throw CircaCLIUsageError("invalid key '\(chord)'") }
        var modifiers: [String] = []
        if !text.isEmpty {
            for part in text.split(separator: "+", omittingEmptySubsequences: false) {
                guard let modifier = modifierNames[part.lowercased()] else {
                    throw CircaCLIUsageError("unknown modifier '\(part)' in '\(chord)' (use Meta, Ctrl, Alt or Shift)")
                }
                if !modifiers.contains(modifier) { modifiers.append(modifier) }
            }
        }
        return (key, modifiers)
    }

    /// Parses `-p key=value` (string) and `-p key:=json` (JSON value).
    public static func parseParam(_ text: String) throws -> (String, CLIControlJSONValue) {
        if let range = text.range(of: ":="), let equals = text.firstIndex(of: "="), range.lowerBound < equals {
            let key = String(text[..<range.lowerBound])
            guard !key.isEmpty else { throw CircaCLIUsageError("invalid parameter '\(text)'") }
            return (key, try parseJSON(String(text[range.upperBound...]), what: "parameter '\(key)'"))
        }
        guard let equals = text.firstIndex(of: "="), equals != text.startIndex else {
            throw CircaCLIUsageError("invalid parameter '\(text)' (use key=value or key:=json)")
        }
        return (String(text[..<equals]), .string(String(text[text.index(after: equals)...])))
    }

    static func parseJSON(_ text: String, what: String) throws -> CLIControlJSONValue {
        do {
            return try JSONDecoder().decode(CLIControlJSONValue.self, from: Data(text.utf8))
        } catch {
            throw CircaCLIUsageError("\(what) is not valid JSON")
        }
    }

    static func help(_ topic: [String]) -> String {
        guard let command = topic.first else { return usage }
        if command == "skills" {
            return "circa skills list | install <codex|claude|agents>\nInstall bundled agent instructions locally. Existing skill folders are preserved. No browser connection required."
        }
        if command == "trace" { return "circa trace --tab <id> -o <new.jsonl> [--timeout <seconds>]\nSave a private event timeline without page addresses, titles or bodies." }
        if command == "mcp" {
            return "circa mcp (--tab <full-id> | --tabs <id1,id2,...>) [--allow-actions]\n" +
                "Serve MCP over stdin/stdout for one tab or 2–16 distinct full UUIDs. With --tabs, each tool requires a tab from that list. Read-only unless --allow-actions is set."
        }
        let matches = CLIControlCatalog.catalog.filter { $0.usage.split(separator: " ").first == Substring(command) }
        guard !matches.isEmpty else { return usage }
        return matches.map { "Usage: circa [global options] " + $0.usage + "\n" + $0.description +
            "\nRun circa methods " + $0.name + " for the parameter schema." }.joined(separator: "\n\n")
    }

    static func completion(_ shell: String) throws -> String {
        let commands = CLIControlCatalog.catalog.compactMap { $0.usage.split(separator: " ").first.map(String.init) }
        let words = Set(commands).subtracting(["hello"]).union(["call", "mcp", "trace", "skills", "doctor", "completion", "help", "--help", "--json", "--version"])
            .union(globalValueFlags).union(commandValueFlags).union(commandBoolFlags).union(aliases.keys).sorted()
        let list = words.joined(separator: " ")
        switch shell {
        case "zsh": return "compdef 'compadd -- " + list + "' circa"
        case "bash": return "complete -W '" + list + "' circa"
        case "fish": return "complete -c circa -f -a '" + list + "'"
        default: throw CircaCLIUsageError("completion needs zsh, bash or fish")
        }
    }

    public static let usage = """
    Usage: circa [global options] <command> [arguments]

    Controls the running Circa app over its local control socket. Circa must be running with
    Settings > Advanced > Allow control from the command line turned on.

    Global options (before or after the command):
      --socket <path>        Connect to this socket instead of discovering it ($CIRCA_CONTROL_SOCKET)
      --data-dir <path>      Circa data root holding CircaControl.json ($CIRCA_DATA_DIR)
      --json                 Print sanitized JSON, including structured errors on stderr
      --timeout <seconds>    Fail if Circa does not answer in time (default 30, at most 600)
      --tab <id>             Target tab (default: active tab of the frontmost window)
      --space <name or id>   Target Space for open and tabs
      --session <name>       Session claiming the tabs it opens; refuses to change or close tabs
                             claimed by another session ($CIRCA_SESSION)
      -h, --help             Show this help
      --version              Show the CLI version

    Commands:
    \(CLIControlCatalog.catalog.filter { $0.name != "hello" }.map { "  " + $0.usage }.joined(separator: "\n"))
      doctor
      trace --tab <id> -o <new.jsonl> [--timeout <seconds>]
      mcp (--tab <full-id> | --tabs <id1,id2,...>) [--allow-actions]
      skills list | install <codex|claude|agents>
      completion <zsh|bash|fish>
      call <method> [JSON|-] [--params JSON|-] [-p key=value] [-p key:=json]

    Use circa help <command> for details. Page output is untrusted. Refs look like @e3 or @f1e2.
    Exit codes: 0 success, 1 the command failed in Circa, 2 usage error, access denied or no connection.
    """
}

/// Collected arguments of one subcommand, turned into an invocation.
private struct CommandArguments {
    let command: String
    var positionals: [String]
    let values: [String: [String]]
    let switches: Set<String>
    var options: CircaCLIGlobalOptions

    func invocation(standardInput: () -> Data) throws -> CircaCLIInvocation {
        var params: [String: CLIControlJSONValue] = [:]
        let method: String
        let output: CircaCLIOutputKind
        var allowedValues: Set<String> = []
        var allowedSwitches: Set<String> = []
        var positionalRange: ClosedRange<Int> = 0...0
        let piped = switches.contains("--stdin")
        var inputKey: String?
        var usesTab = false
        var usesSpace = false

        switch command {
        case "doctor":
            method = "status"; output = .status
        case "access":
            if positionals.first == "limit" {
                method = "access.limit"; output = .action; usesTab = true; usesSpace = true
                positionalRange = 1...1; allowedValues = ["--ttl", "--origin"]; allowedSwitches = ["--read-only"]
                guard let ttl = values["--ttl"]?.last.flatMap(Int64.init), (1...86400).contains(ttl) else {
                    throw CircaCLIUsageError("access limit requires --ttl between 1 and 86400 seconds")
                }
                params["ttl"] = .int(ttl)
                if let origin = values["--origin"]?.last { params["origin"] = .string(origin) }
                if let space = options.space { params["space"] = .string(space) }
                if switches.contains("--read-only") { params["readOnly"] = true }
            } else {
                method = "access.status"; output = .action
            }
        case "isolate":
            output = .action
            if positionals.first == "destroy" {
                method = "spaces.destroyIsolation"; positionalRange = 2...2; allowedValues = ["--confirm"]
                guard positionals.count == 2, let id = UUID(uuidString: positionals[1]),
                      let confirmation = values["--confirm"]?.last.flatMap(UUID.init(uuidString:)) else {
                    throw CircaCLIUsageError("isolate destroy <space-id> --confirm <profile-id> requires both full UUIDs")
                }
                params = ["spaceID": .string(id.uuidString), "profileID": .string(confirmation.uuidString)]
            } else {
                method = "spaces.isolate"; positionalRange = 1...1; allowedSwitches = ["--foreground"]
                params["name"] = .string(positionals.first ?? "")
                params["activate"] = .bool(switches.contains("--foreground"))
            }
        case "skills":
            method = "local.skills"; output = .action; positionalRange = 1...2
            if positionals != ["list"] {
                guard positionals.count == 2, positionals[0] == "install",
                      ["codex", "claude", "agents"].contains(positionals[1]) else {
                    throw CircaCLIUsageError("skills list | install <codex|claude|agents>")
                }
                params["agent"] = .string(positionals[1])
            }
        case "mcp":
            guard !options.json else { throw CircaCLIUsageError("mcp uses stdio and does not take --json") }
            let tabs: [String]
            if let lists = values["--tabs"] {
                guard options.tab == nil, lists.count == 1 else {
                    throw CircaCLIUsageError("Choose one --tab or one --tabs list for mcp")
                }
                let ids = lists[0].split(separator: ",", omittingEmptySubsequences: false)
                tabs = ids.compactMap { UUID(uuidString: String($0))?.uuidString }
                guard (2...16).contains(ids.count), Set(tabs).count == ids.count else {
                    throw CircaCLIUsageError("mcp --tabs needs 2–16 distinct full UUIDs separated by commas")
                }
            } else if let id = options.tab, let tab = UUID(uuidString: id) {
                tabs = [tab.uuidString]
            } else {
                throw CircaCLIUsageError("mcp requires --tab <full UUID> or --tabs <id1,id2,...>")
            }
            method = "local.mcp"; usesTab = true; allowedSwitches = ["--allow-actions"]; allowedValues = ["--tabs"]
            output = .mcp(actions: switches.contains("--allow-actions"), tabs: tabs)
        case "trace":
            guard options.tab != nil, let path = values["-o"]?.last, !path.isEmpty else {
                throw CircaCLIUsageError("trace requires --tab <id> and -o <new.jsonl>")
            }
            method = "tabs.watch"; output = .trace(path); usesTab = true; allowedValues = ["-o"]
            params = ["network": true, "console": true, "downloads": true, "timeoutMs": .int(pageTimeoutMs)]
        case "upload":
            guard options.tab != nil, (2...17).contains(positionals.count), let origin = values["--origin"]?.last else {
                throw CircaCLIUsageError("upload <target> <file> [file ...] requires 1–16 files, --tab <id> and --origin <origin>")
            }
            method = "tabs.upload"; output = .upload(Array(positionals.dropFirst())); usesTab = true; positionalRange = 2...17
            allowedValues = ["--origin"]
            let target = CircaCLIParser.target(positionals[0])
            params[target.key] = target.value
            params["origin"] = .string(origin)
            params["filename"] = .string((positionals[1] as NSString).lastPathComponent)
            params["dataBase64"] = ""
            if positionals.count > 2 {
                params["additional"] = .array(positionals.dropFirst(2).map {
                    ["filename": .string(($0 as NSString).lastPathComponent), "dataBase64": ""]
                })
            }
        case "find":
            usesTab = true; positionalRange = 2...2
            allowedValues = ["--name"]
            allowedSwitches = ["--click"]
            if switches.contains("--click") {
                method = "tabs.click"; output = .action
                params["strict"] = true
            } else { method = "tabs.find"; output = .snapshot }
            guard positionals.first == "role" else { throw CircaCLIUsageError("find role <role> [--name <text>]") }
            params["role"] = .string(positionals.last ?? "")
            if let name = values["--name"]?.last { params["name"] = .string(name) }
        case "get", "is":
            method = "tabs.\(command)"; output = command == "get" ? .eval : .predicate
            usesTab = true; positionalRange = 2...2
            if positionals.count == 2 {
                params["property"] = .string(positionals[0])
                let target = CircaCLIParser.target(positionals[1])
                params[target.key] = target.value
            }
        case "watch":
            guard options.tab != nil else { throw CircaCLIUsageError("watch requires --tab") }
            method = "tabs.watch"; output = .stream; usesTab = true
            allowedSwitches = ["--network", "--downloads", "--console", "--details"]
            allowedValues = ["--origin"]
            if switches.contains("--details") || values["--origin"] != nil {
                guard switches.contains("--network"), switches.contains("--details"), let origin = values["--origin"]?.last else {
                    throw CircaCLIUsageError("Detailed events require --network --details --origin <origin>")
                }
                params["origin"] = .string(origin)
            }
            for flag in allowedSwitches where switches.contains(flag) { params[String(flag.dropFirst(2))] = true }
            params["timeoutMs"] = .int(pageTimeoutMs)
        case "downloads", "network":
            method = "tabs.\(command)"; output = .call; usesTab = true
        case "pdf":
            guard let path = values["-o"]?.last, !path.isEmpty else { throw CircaCLIUsageError("pdf requires -o <path>") }
            method = "tabs.pdf"; usesTab = true; output = .pdf(path); allowedValues = ["-o"]
        case "status":
            method = "status"; output = .status
        case "methods":
            method = "methods"; output = .methods; positionalRange = 0...1
            if let name = positionals.first { params["name"] = .string(name) }
        case "call":
            method = "call"; output = .call; positionalRange = 1...2
            allowedValues = ["--params", "-p"]
        case "sessions":
            if positionals.first == "create" {
                let temporary = switches.contains("--temporary")
                guard positionals.count == 2, temporary != switches.contains("--persistent") else {
                    throw CircaCLIUsageError("sessions create <name> requires either --temporary or --persistent")
                }
                positionalRange = 2...2; allowedSwitches = ["--temporary", "--persistent"]
                method = "sessions.create"; output = .action
                params["session"] = .string(try CircaCLIParser.sessionName(positionals[1], source: "session name"))
                params[temporary ? "temporary" : "persistent"] = true
            } else if positionals.first == "close" {
                method = "sessions.close"; output = .action; positionalRange = 1...2
                let name = try positionals.count > 1 ? CircaCLIParser.sessionName(positionals[1], source: "session name") : options.session
                guard let name else { throw CircaCLIUsageError("sessions close needs a session name, --session or $CIRCA_SESSION") }
                params["session"] = .string(name)
            } else if let first = positionals.first {
                throw CircaCLIUsageError("unknown sessions subcommand '\(first)'")
            } else {
                method = "sessions.list"; output = .inventory(.sessions)
            }
        case "claim":
            method = "tabs.claim"; output = .action; usesTab = true
            allowedSwitches = ["--force"]
            guard let session = options.session else { throw CircaCLIUsageError("claim needs --session or $CIRCA_SESSION") }
            params["session"] = .string(session)
            if switches.contains("--force") { params["force"] = true }
        case "release":
            method = "tabs.release"; output = .action; usesTab = true
        case "spaces":
            if positionals.first == "activate" {
                method = "spaces.activate"; output = .action; positionalRange = 1...2
                allowedValues = ["--window"]
                let space = positionals.count > 1 ? positionals[1] : options.space
                guard let space else { throw CircaCLIUsageError("spaces activate needs a Space name or id") }
                params["space"] = .string(space)
                if let window = values["--window"]?.last { params["window"] = CircaCLIParser.identifier(window) }
                usesSpace = true
            } else if let first = positionals.first {
                throw CircaCLIUsageError("unknown spaces subcommand '\(first)'")
            } else {
                method = "spaces.list"; output = .inventory(.spaces)
            }
        case "windows":
            method = "windows.list"; output = .inventory(.windows)
        case "tabs":
            method = "tabs.list"; output = .inventory(.tabs)
            allowedValues = ["--window", "--search"]; allowedSwitches = ["--all"]; usesSpace = true
            if let search = values["--search"]?.last {
                params["search"] = .string(try CircaCLIParser.nonEmpty(search, "--search"))
            }
            if switches.contains("--all") && options.sessionIsExplicit {
                throw CircaCLIUsageError("tabs: use either --session or --all")
            }
            if let space = options.space { params["space"] = .string(space) }
            if let window = values["--window"]?.last { params["window"] = CircaCLIParser.identifier(window) }
        case "open":
            method = "tabs.open"; output = .opened; positionalRange = 1...1
            allowedValues = ["--window", "--viewport"]; allowedSwitches = ["--foreground", "--no-wait"]; usesSpace = true
            if let viewport = values["--viewport"]?.last { params["viewport"] = .string(viewport) }
            if let window = values["--window"]?.last { params["window"] = CircaCLIParser.identifier(window) }
            params["url"] = .string(positionals.first ?? "")
            if let space = options.space { params["space"] = .string(space) }
            params["activate"] = .bool(switches.contains("--foreground"))
            params["wait"] = .bool(!switches.contains("--no-wait"))
            if !switches.contains("--no-wait") { params["timeoutMs"] = .int(pageTimeoutMs) }
        case "navigate":
            method = "tabs.navigate"; output = .action; positionalRange = 1...1
            allowedSwitches = ["--no-wait"]; usesTab = true
            params["url"] = .string(positionals.first ?? "")
            params["wait"] = .bool(!switches.contains("--no-wait"))
            if !switches.contains("--no-wait") { params["timeoutMs"] = .int(pageTimeoutMs) }
        case "activate", "close":
            method = "tabs.\(command)"; output = .action; positionalRange = 0...1; usesTab = true
            if command == "close" {
                allowedSwitches = ["--force"]
                if switches.contains("--force") { params["force"] = true }
            }
            if let positional = positionals.first {
                if let tab = options.tab, tab != positional {
                    throw CircaCLIUsageError("\(command): tab given twice ('\(positional)' and --tab \(tab))")
                }
                params["tab"] = CircaCLIParser.identifier(positional)
            }
        case "reload", "back", "forward":
            method = "tabs.\(command)"; output = .action; usesTab = true
            params["timeoutMs"] = .int(pageTimeoutMs)
        case "wait":
            method = "tabs.wait"; output = .action; usesTab = true
            allowedValues = ["--selector", "--state", "--text", "--ms"]; allowedSwitches = ["--load", "--network-idle"]
            if switches.contains("--network-idle") { params["networkIdle"] = true }
            if let selector = values["--selector"]?.last {
                params["selector"] = .string(try CircaCLIParser.nonEmpty(selector, "--selector"))
            }
            if let state = values["--state"]?.last {
                guard params["selector"] != nil, CLIControlSelectorState(rawValue: state) != nil else {
                    throw CircaCLIUsageError("wait: --state needs --selector and one of attached, detached, visible or hidden")
                }
                params["state"] = .string(state)
            }
            if let text = values["--text"]?.last { params["text"] = .string(try CircaCLIParser.nonEmpty(text, "--text")) }
            if let ms = values["--ms"]?.last { params["ms"] = .int(try positiveInteger(ms, "--ms")) }
            if switches.contains("--load") || params.isEmpty { params["load"] = true }
            params["timeoutMs"] = .int(pageTimeoutMs)
        case "read":
            method = "tabs.read"; output = .pageText; usesTab = true
            allowedValues = ["--max-chars"]
            if let limit = values["--max-chars"]?.last { params["maxChars"] = .int(try positiveInteger(limit, "--max-chars")) }
        case "snapshot":
            method = "tabs.snapshot"; output = .snapshot; usesTab = true
            allowedValues = ["--selector", "--max-elements"]; allowedSwitches = ["-i", "--all", "--diff"]
            if switches.contains("--diff") { params["diff"] = true }
            if switches.contains("-i") && switches.contains("--all") {
                throw CircaCLIUsageError("snapshot: use either -i or --all")
            }
            params["interactive"] = .bool(switches.contains("-i"))
            if let selector = values["--selector"]?.last { params["selector"] = .string(selector) }
            if let limit = values["--max-elements"]?.last {
                params["maxElements"] = .int(try positiveInteger(limit, "--max-elements"))
            }
        case "hover", "drag":
            method = "tabs.\(command)"; output = .action; usesTab = true
            positionalRange = command == "hover" ? 1...1 : 2...2
            if let source = positionals.first {
                let target = CircaCLIParser.target(source)
                params[target.key] = target.value
            }
            if command == "drag", positionals.count == 2 { params["destination"] = .string(positionals[1]) }
        case "frame":
            guard let action = positionals.first, ["snapshot", "click", "fill"].contains(action),
                  options.tab != nil, let origin = values["--origin"]?.last else {
                throw CircaCLIUsageError("frame snapshot|click|fill needs --tab <id> and --origin <frame-origin>")
            }
            method = "tabs.frame"; usesTab = true; allowedValues = ["--origin", "--name"]
            params = ["origin": .string(origin), "action": .string(action)]
            if let name = values["--name"]?.last { params["name"] = .string(name) }
            if action == "snapshot" {
                output = .snapshot; positionalRange = 1...1; allowedSwitches = ["-i"]
                params["interactive"] = .bool(switches.contains("-i"))
            } else {
                output = .action; positionalRange = action == "click" || piped ? 2...2 : 3...3
                if positionals.count >= 2 {
                    let target = CircaCLIParser.target(positionals[1])
                    params[target.key] = target.value
                }
                if action == "fill" {
                    inputKey = "value"
                    if !piped && positionals.count == 3 { params["value"] = .string(positionals[2]) }
                }
            }
        case "click":
            method = "tabs.click"; output = .action; usesTab = true; positionalRange = 0...1
            allowedValues = ["--x", "--y"]
            let x = values["--x"]?.last, y = values["--y"]?.last
            if let target = positionals.first {
                guard x == nil, y == nil else { throw CircaCLIUsageError("click: use a target or --x/--y, not both") }
                let (key, value) = CircaCLIParser.target(target)
                params[key] = value
            } else {
                guard let x, let y else { throw CircaCLIUsageError("click needs an @ref, a selector, or --x and --y") }
                params["x"] = try coordinate(x, "--x")
                params["y"] = try coordinate(y, "--y")
            }
        case "fill":
            method = "tabs.fill"; output = .action; usesTab = true; positionalRange = piped ? 1...1 : 2...2
            inputKey = "value"
            if positionalRange.contains(positionals.count) {
                let (key, value) = CircaCLIParser.target(positionals[0])
                params[key] = value
                if !piped { params["value"] = .string(positionals[1]) }
            }
        case "type":
            method = "tabs.type"; output = .action; usesTab = true; positionalRange = piped ? 0...1 : 1...2
            inputKey = "text"
            if positionals.count == positionalRange.upperBound {
                let (key, value) = CircaCLIParser.target(positionals[0])
                params[key] = value
            }
            if !piped { params["text"] = .string(positionals.last ?? "") }
        case "press":
            method = "tabs.press"; output = .action; usesTab = true; positionalRange = 1...1
            allowedValues = ["--target"]
            let (key, modifiers) = try CircaCLIParser.parseKeyChord(positionals.first ?? "")
            params["key"] = .string(key)
            if !modifiers.isEmpty { params["modifiers"] = .array(modifiers.map { .string($0) }) }
            if let target = values["--target"]?.last {
                let (targetKey, value) = CircaCLIParser.target(target)
                params[targetKey] = value
            }
        case "dialog":
            method = "tabs.dialog"; output = .action; usesTab = true; positionalRange = 0...1
            let action = positionals.first ?? "status"
            guard ["status", "accept", "dismiss"].contains(action), options.tab != nil else {
                throw CircaCLIUsageError("dialog [status|accept|dismiss] requires --tab <id>")
            }
            params["action"] = .string(action)
            if action == "accept" { inputKey = "text" }
        case "eval":
            method = "tabs.eval"; output = .eval; usesTab = true; positionalRange = piped ? 0...0 : 1...1
            inputKey = "expression"
            if options.timeout != CircaCLIGlobalOptions.defaultTimeout { params["timeoutMs"] = .int(pageTimeoutMs) }
            allowedSwitches = ["--no-await"]
            if !piped { params["expression"] = .string(positionals.first ?? "") }
            params["awaitPromise"] = .bool(!switches.contains("--no-await"))
        case "viewport":
            method = "tabs.viewport"; usesTab = true; output = .action; positionalRange = 1...1
            params["viewport"] = .string(positionals.first ?? "")
        case "screenshot":
            method = "tabs.screenshot"; usesTab = true
            if switches.contains("--tiles") {
                allowedValues = ["-o"]; allowedSwitches = ["--tiles", "--full-page"]
                guard options.tab != nil, let directory = values["-o"]?.last, !directory.isEmpty else {
                    throw CircaCLIUsageError("screenshot --tiles requires --tab <id> -o <new-directory>")
                }
                params["fullPage"] = true
                params["tileIndex"] = 0
                output = .screenshotTiles(directory)
            } else {
                allowedValues = ["--width", "-o"]; allowedSwitches = ["--full-page", "--raw-base64"]
                params["fullPage"] = .bool(switches.contains("--full-page"))
                if let width = values["--width"]?.last { params["width"] = .int(try positiveInteger(width, "--width")) }
                output = .screenshot(outputPath: values["-o"]?.last, rawBase64: switches.contains("--raw-base64"))
            }
        default:
            throw CircaCLIUsageError("unknown command '\(command)'")
        }

        if inputKey != nil { allowedSwitches.insert("--stdin") }
        if CLIControlCatalog.byName[method]?.properties["strict"] != nil {
            if options.timeout != CircaCLIGlobalOptions.defaultTimeout { params["timeoutMs"] = .int(pageTimeoutMs) }
            allowedSwitches.insert("--strict")
            if switches.contains("--strict") { params["strict"] = true }
        }
        if let unexpected = values.keys.sorted().first(where: { !allowedValues.contains($0) }) {
            throw CircaCLIUsageError("\(command): option '\(unexpected)' does not apply")
        }
        if let unexpected = switches.sorted().first(where: { !allowedSwitches.contains($0) }) {
            throw CircaCLIUsageError("\(command): option '\(unexpected)' does not apply")
        }
        guard positionalRange.contains(positionals.count) else {
            if positionals.count < positionalRange.lowerBound {
                throw CircaCLIUsageError("\(command): missing argument")
            }
            if piped { throw CircaCLIUsageError("unexpected argument with --stdin") }
            throw CircaCLIUsageError("\(command): unexpected argument '\(positionals[positionalRange.upperBound])'")
        }
        if options.space != nil && !usesSpace && command != "call" {
            throw CircaCLIUsageError("\(command): option '--space' does not apply")
        }
        if let tab = options.tab {
            guard usesTab || command == "call" else { throw CircaCLIUsageError("\(command): option '--tab' does not apply") }
            if usesTab && params["tab"] == nil { params["tab"] = CircaCLIParser.identifier(tab) }
        }

        if command == "call" {
            return try callInvocation(standardInput: standardInput)
        }
        if piped, let inputKey {
            let input = standardInput()
            guard !input.isEmpty, input.count <= CLIControlMaxRequestBytes, let text = String(data: input, encoding: .utf8) else {
                throw CircaCLIUsageError("--stdin needs non-empty UTF-8 input of at most 1 MiB")
            }
            params[inputKey] = .string(text)
        }
        let listsEverything = command == "tabs" && switches.contains("--all")
        if let session = options.session, CircaCLIParser.sessionMethods.contains(method), params["session"] == nil, !listsEverything,
           method != "tabs.snapshot" || params["diff"] == true {
            params["session"] = .string(session)
        }
        if let url = params["url"]?.stringValue, url.isEmpty {
            throw CircaCLIUsageError("\(command): the URL is empty")
        }
        do { try CLIControlCatalog.byName[method]?.validate(params) }
        catch let body as CLIControlErrorBody { throw CircaCLIUsageError(body.message) }
        return CircaCLIInvocation(options: options, command: command, method: method, params: params, output: output)
    }

    private func callInvocation(standardInput: () -> Data) throws -> CircaCLIInvocation {
        let method = positionals[0]
        guard !method.isEmpty, !method.hasPrefix("-") else { throw CircaCLIUsageError("call: invalid method name") }
        var sources: [String] = []
        if positionals.count == 2 { sources.append(positionals[1]) }
        sources += values["--params"] ?? []
        guard sources.count <= 1 else { throw CircaCLIUsageError("call: give the JSON params once") }
        var params: [String: CLIControlJSONValue] = [:]
        if let source = sources.first {
            let text: String
            if source == "-" {
                let data = standardInput()
                guard data.count <= CLIControlMaxRequestBytes else { throw CircaCLIUsageError("call: input exceeds 1 MiB") }
                guard let input = String(data: data, encoding: .utf8) else {
                    throw CircaCLIUsageError("call: standard input is not UTF-8")
                }
                text = input
            } else {
                text = source
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                guard case .object(let object) = try CircaCLIParser.parseJSON(trimmed, what: "call params") else {
                    throw CircaCLIUsageError("call params must be a JSON object")
                }
                params = object
            }
        }
        for entry in values["-p"] ?? [] {
            let (key, value) = try CircaCLIParser.parseParam(entry)
            params[key] = value
        }
        if let tab = options.tab, params["tab"] == nil { params["tab"] = CircaCLIParser.identifier(tab) }
        if let space = options.space, params["space"] == nil { params["space"] = .string(space) }
        if let session = options.session, CircaCLIParser.sessionMethods.contains(method), params["session"] == nil {
            params["session"] = .string(session)
        }
        return CircaCLIInvocation(options: options, command: "call", method: method, params: params, output: .call)
    }

    /// Page waits end before the CLI stops listening, so Circa reports the timeout itself.
    /// Circa accepts at most 120 s per page wait.
    private var pageTimeoutMs: Int64 {
        Int64(min(120_000, max(500, (options.timeout - 1) * 1000)))
    }

    private func positiveInteger(_ text: String, _ flag: String) throws -> Int64 {
        guard let value = Int64(text), value > 0 else { throw CircaCLIUsageError("\(flag) must be a positive integer") }
        return value
    }

    private func coordinate(_ text: String, _ flag: String) throws -> CLIControlJSONValue {
        guard let value = Double(text), value.isFinite, value >= 0 else {
            throw CircaCLIUsageError("\(flag) must be a non-negative number")
        }
        return .number(value)
    }
}
