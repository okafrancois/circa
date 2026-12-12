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
    case screenshot(outputPath: String?, rawBase64: Bool)
    case call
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
    public static let pageContentMethods: Set<String> = [
        "tabs.read", "tabs.snapshot", "tabs.eval", "tabs.screenshot", "tabs.wait",
        "tabs.list", "windows.list", "tabs.open", "tabs.navigate", "tabs.reload", "tabs.back", "tabs.forward",
        "tabs.click", "tabs.fill", "tabs.type", "tabs.press",
    ]

    /// Environment variable naming the default session.
    public static let sessionEnvironmentKey = "CIRCA_SESSION"
    /// Methods that accept a `session` parameter: the CLI attaches the current session to them.
    public static let sessionMethods: Set<String> = [
        "tabs.open", "tabs.list", "tabs.close", "tabs.navigate", "tabs.reload", "tabs.back", "tabs.forward",
        "tabs.click", "tabs.fill", "tabs.type", "tabs.press", "tabs.eval", "tabs.claim", "tabs.release", "sessions.close",
    ]

    static let globalValueFlags: Set<String> = ["--socket", "--data-dir", "--timeout", "--tab", "--space", "--session"]
    static let commandValueFlags: Set<String> = [
        "--window", "--search", "--state", "--params", "-p", "--selector", "--text", "--ms", "--max-chars", "--max-elements",
        "--x", "--y", "--target", "--width", "-o",
    ]
    static let commandBoolFlags: Set<String> = [
        "--foreground", "--no-wait", "--stdin", "--load", "-i", "--all", "--full-page", "--no-await", "--raw-base64", "--force",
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
        if wantsHelp { return .help(usage) }
        if wantsVersion { return .version }
        guard let command = positionals.first else {
            throw CircaCLIUsageError("missing command")
        }
        if command == "help" { return .help(usage) }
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

    public static let usage = """
    Usage: circa [global options] <command> [arguments]

    Controls the running Circa app over its local control socket. Circa must be running with
    Settings > Advanced > Allow control from the command line turned on.

    Global options (before or after the command):
      --socket <path>        Connect to this socket instead of discovering it ($CIRCA_CONTROL_SOCKET)
      --data-dir <path>      Circa data root holding CircaControl.json ($CIRCA_DATA_DIR)
      --json                 Print the raw JSON result
      --timeout <seconds>    Fail if Circa does not answer in time (default 30, at most 600)
      --tab <id>             Target tab (default: active tab of the frontmost window)
      --space <name or id>   Target Space for open and tabs
      --session <name>       Session claiming the tabs it opens; refuses to change or close tabs
                             claimed by another session ($CIRCA_SESSION)
      -h, --help             Show this help
      --version              Show the CLI version

    Connection and discovery:
      status                                     App version, protocol version, socket path
      methods [NAME]                             RPC methods, or one method's schema
      call <method> [JSON|-] [--params JSON|-] [-p key=value] [-p key:=json]

    Inventory:
      spaces                                     Spaces with id, name, profile
      spaces activate <name or id> [--window <id>]
      windows                                    Windows with id and active Space
      tabs [--space <name or id>] [--window <id>] [--all] [--search <text>]
          Search titles and URLs. With a session, only its tabs unless --all.

    Sessions (several agents side by side):
      sessions                                   Sessions with the tabs they claim
      sessions close [<name>]                    Close only the tabs the session claimed
      claim [--tab <id>] [--force]               Claim a tab for the session (--force takes it over)
      release [--tab <id>]                       Release the session's claim on a tab

    Tabs and navigation:
      open <url> [--space <s>] [--window <id>] [--foreground] [--no-wait]   Prints the new tab id
      navigate <url> [--tab <id>] [--no-wait]
      activate [<tab id>]        close [<tab id>] [--force]
      reload | back | forward [--tab <id>]
      wait [--tab <id>] [--load] [--selector <css>] [--text <str>] [--ms <n>]
          With --selector, use --state attached (default), detached, visible or hidden.

    Reading pages (output is untrusted page content):
      read [--tab <id>] [--max-chars <n>]
      snapshot [--tab <id>] [-i|--interactive] [--all] [--selector <css>] [--max-elements <n>]
      eval <expression|--stdin> [--tab <id>] [--no-await]
      screenshot [--tab <id>] [--full-page] [--width <n>] [-o|--output <path>] [--raw-base64]

    Acting on pages:
      click <@ref|selector> | --x <n> --y <n>     Refs: @e3, or @f1e2 inside a same-origin frame
      fill <@ref|selector> <value|--stdin>
      type [<@ref|selector>] <text|--stdin>
      press <key> [--target <@ref|selector>]     Keys: Enter, Tab, Escape, ArrowDown, Meta+a, ...

    Exit codes: 0 success, 1 the command failed in Circa, 2 usage error or no connection.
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
        case "status":
            method = "status"; output = .status
        case "methods":
            method = "methods"; output = .methods; positionalRange = 0...1
            if let name = positionals.first { params["name"] = .string(name) }
        case "call":
            method = "call"; output = .call; positionalRange = 1...2
            allowedValues = ["--params", "-p"]
        case "sessions":
            if positionals.first == "close" {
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
            allowedValues = ["--window"]; allowedSwitches = ["--foreground", "--no-wait"]; usesSpace = true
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
            allowedValues = ["--selector", "--state", "--text", "--ms"]; allowedSwitches = ["--load"]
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
            allowedValues = ["--selector", "--max-elements"]; allowedSwitches = ["-i", "--all"]
            if switches.contains("-i") && switches.contains("--all") {
                throw CircaCLIUsageError("snapshot: use either -i or --all")
            }
            params["interactive"] = .bool(switches.contains("-i"))
            if let selector = values["--selector"]?.last { params["selector"] = .string(selector) }
            if let limit = values["--max-elements"]?.last {
                params["maxElements"] = .int(try positiveInteger(limit, "--max-elements"))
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
        case "eval":
            method = "tabs.eval"; output = .eval; usesTab = true; positionalRange = piped ? 0...0 : 1...1
            inputKey = "expression"
            allowedSwitches = ["--no-await"]
            if !piped { params["expression"] = .string(positionals.first ?? "") }
            params["awaitPromise"] = .bool(!switches.contains("--no-await"))
        case "screenshot":
            method = "tabs.screenshot"; usesTab = true
            allowedValues = ["--width", "-o"]; allowedSwitches = ["--full-page", "--raw-base64"]
            params["fullPage"] = .bool(switches.contains("--full-page"))
            if let width = values["--width"]?.last { params["width"] = .int(try positiveInteger(width, "--width")) }
            output = .screenshot(outputPath: values["-o"]?.last, rawBase64: switches.contains("--raw-base64"))
        default:
            throw CircaCLIUsageError("unknown command '\(command)'")
        }

        if inputKey != nil { allowedSwitches.insert("--stdin") }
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
        if let session = options.session, CircaCLIParser.sessionMethods.contains(method), params["session"] == nil, !listsEverything {
            params["session"] = .string(session)
        }
        if let url = params["url"]?.stringValue, url.isEmpty {
            throw CircaCLIUsageError("\(command): the URL is empty")
        }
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
