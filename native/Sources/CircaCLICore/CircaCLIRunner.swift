import CLIControlCore
import Foundation

/// Runs one `circa` invocation end to end: parse, discover, connect, hello, call, print.
/// Never launches Circa.
public struct CircaCLIRunner {
    public var environment: [String: String]
    public var defaultDataRoot: URL
    public var temporaryDirectory: URL
    public var currentDirectory: String
    public var version: String
    public var standardInput: () -> Data
    public var writeOutput: (String) -> Void
    public var writeError: (String) -> Void
    public var makeNonce: () -> String

    public init(environment: [String: String] = ProcessInfo.processInfo.environment,
                defaultDataRoot: URL = CircaCLIRunner.productDataRoot(),
                temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                currentDirectory: String = FileManager.default.currentDirectoryPath,
                version: String = CircaCLIRunner.bundleVersion(),
                standardInput: @escaping () -> Data = { FileHandle.standardInput.readData(ofLength: CLIControlMaxRequestBytes + 1) },
                writeOutput: @escaping (String) -> Void = { FileHandle.standardOutput.write(Data($0.utf8)) },
                writeError: @escaping (String) -> Void = { FileHandle.standardError.write(Data($0.utf8)) },
                makeNonce: @escaping () -> String = CLIControlUntrustedContent.makeNonce) {
        self.environment = environment
        self.defaultDataRoot = defaultDataRoot
        self.temporaryDirectory = temporaryDirectory
        self.currentDirectory = currentDirectory
        self.version = version
        self.standardInput = standardInput
        self.writeOutput = writeOutput
        self.writeError = writeError
        self.makeNonce = makeNonce
    }

    /// `~/Library/Application Support/<data directory>`: the product's default data root.
    public static func productDataRoot() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent(CLIControlDefaults.dataDirectoryName, isDirectory: true)
    }

    /// The enclosing app's version when the CLI runs from `Contents/MacOS`, else "development".
    public static func bundleVersion() -> String {
        if let executable = Bundle.main.executableURL ?? CommandLine.arguments.first.map({ URL(fileURLWithPath: $0) }),
           let version = enclosingVersion(of: executable) { return version }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    static func enclosingVersion(of executable: URL) -> String? {
        let directory = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        let contents = directory.deletingLastPathComponent()
        guard directory.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              let bundle = Bundle(url: contents.deletingLastPathComponent()) else { return nil }
        return bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    public func run(_ arguments: [String]) -> Int32 {
        let json = arguments.prefix(while: { $0 != "--" }).contains("--json")
        func failure(_ code: String, _ message: String) {
            let body = CLIControlErrorBody(code: code, message: message)
            writeError(json ? CircaCLIFormatter(json: true).render(body) : "circa: \(CLIControlUntrustedContent.sanitize(message))\n")
        }
        let parsed: CircaCLIParseResult
        do {
            parsed = try CircaCLIParser.parse(arguments, environment: environment, standardInput: standardInput)
        } catch let error as CircaCLIUsageError {
            failure("usage", error.message + (json ? "" : "\nRun 'circa --help' for usage."))
            return CircaCLIExitCode.unavailable
        } catch {
            failure("failure", String(describing: error))
            return CircaCLIExitCode.unavailable
        }
        switch parsed {
        case .help(let text):
            writeOutput(text.hasSuffix("\n") ? text : text + "\n")
            return CircaCLIExitCode.success
        case .version:
            writeOutput("circa \(version) (control protocol \(CLIControlProtocolVersion))\n")
            return CircaCLIExitCode.success
        case .run(let invocation):
            do {
                try execute(invocation)
                return CircaCLIExitCode.success
            } catch let error as CircaCLIClientError {
                if case .rpc(let body) = error {
                    writeError(CircaCLIFormatter(json: invocation.options.json, makeNonce: makeNonce).render(body))
                } else {
                    failure("client", error.message)
                }
                return error.exitCode
            } catch {
                failure("failure", String(describing: error))
                return CircaCLIExitCode.failure
            }
        }
    }

    func execute(_ invocation: CircaCLIInvocation) throws {
        if invocation.method == "local.skills" {
            let result = try CircaAgentSkills.run(agent: invocation.params["agent"]?.stringValue, environment: environment)
            writeOutput(CircaCLIFormatter(json: invocation.options.json).render(invocation, result: result))
            return
        }
        if case .mcp(let actions, let tabs) = invocation.output {
            try serveMCP(invocation.options, tabs: tabs, actions: actions)
            return
        }
        let socketPath = try resolveSocket(invocation.options)
        let client = CircaCLIClient(socketPath: socketPath, timeout: invocation.options.timeout)
        defer { client.close() }
        try client.connect()
        let hello = try client.hello(clientVersion: version)
        // Earlier v1 servers silently ignore unknown parameters. Never report a successful
        // wait or a filtered inventory unless the running browser supports the condition.
        var conditions = ["strict", "networkIdle", "console", "details"]
        if invocation.method == "tabs.open" { conditions.append("viewport") }
        if invocation.method == "tabs.screenshot" { conditions.append("tileIndex") }
        if invocation.method == "spaces.isolate" { conditions.append("activate") }
        if invocation.method == "tabs.upload" { conditions.append("additional") }
        if invocation.method == "tabs.click" { conditions.append("role") }
        if let key = ["tabs.wait": "state", "tabs.list": "search", "tabs.snapshot": "diff"][invocation.method] {
            conditions.append(key)
        }
        let requested = conditions.filter { invocation.params[$0] != nil }
        if !requested.isEmpty {
            let catalog = try client.call("methods", params: ["name": .string(invocation.method)])
            if let condition = requested.first(where: { catalog["methods"]?[0]?["params"]?["properties"]?[$0] == nil }) {
                throw CircaCLIClientError.localFailure("The running Circa does not support \(invocation.method) with \(condition). Update Circa.")
            }
        }
        let formatter = CircaCLIFormatter(json: invocation.options.json, makeNonce: makeNonce)
        var params = invocation.params
        if case .upload(let paths) = invocation.output {
            var total = 0
            var extra: [CLIControlJSONValue] = []
            for (index, path) in paths.enumerated() {
                let file = try CircaCLIFileInput.read(absolute(path))
                total += file.count
                guard total <= 524288 else {
                    throw CircaCLIClientError.localFailure("Attachments exceed 512 KiB in total.")
                }
                let bytes = CLIControlJSONValue.string(file.base64EncodedString())
                if index == 0 { params["dataBase64"] = bytes }
                else { extra.append(["filename": .string((path as NSString).lastPathComponent), "dataBase64": bytes]) }
            }
            if !extra.isEmpty { params["additional"] = .array(extra) }
        }
        if case .trace(let path) = invocation.output {
            let trace = try CircaCLITrace(path: absolute(path))
            let end = try client.call(invocation.method, params: params) { try trace.append($0) }
            try trace.append(end)
            try trace.finish()
            writeOutput(formatter.render(invocation, result: ["path": .string(path), "events": .int(trace.count)]))
            return
        }
        if case .screenshotTiles(let directory) = invocation.output {
            let result = try CircaCLIScreenshotTiles.save(to: absolute(directory)) { index, source in
                params["tileIndex"] = .int(index)
                params["tileSource"] = source.map { .string($0) }
                return try client.call(invocation.method, params: params)
            }
            writeOutput(formatter.render(invocation, result: result))
            return
        }
        var result = try client.call(invocation.method, params: params) { event in
            writeOutput(formatter.render(invocation, result: event))
        }
        if invocation.method == "status", var fields = result.objectValue {
            // The client knows which socket it reached; fill in what the app did not report.
            if fields["socket"] == nil { fields["socket"] = .string(socketPath) }
            if fields["protocol"] == nil, let version = hello["protocol"] { fields["protocol"] = version }
            if invocation.command == "doctor" {
                let catalog = try client.call("methods", params: nil)
                let names = Set(catalog["methods"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? [])
                let missing = Set(CLIControlCatalog.byName.keys).subtracting(names)
                fields["clientVersion"] = .string(version)
                fields["methodCount"] = .int(Int64(names.count))
                fields["missingMethods"] = .string(missing.sorted().joined(separator: ", "))
                fields["compatible"] = .bool(missing.isEmpty)
                if names.contains("access.status") {
                    let access = try client.call("access.status", params: nil)
                    fields["limited"] = access["limited"]
                    fields["expired"] = access["expired"]
                }
            }
            result = .object(fields)
        }
        if case .screenshot(let outputPath, let rawBase64) = invocation.output {
            let path = outputPath.map(absolute) ?? CircaCLIScreenshot.defaultPath(temporaryDirectory: temporaryDirectory)
            let reduced = result["reduced"] == true
            result = try CircaCLIScreenshot.save(result, to: path, rawBase64: rawBase64)
            if reduced && !invocation.options.json {
                writeError("circa: Full-page image is much narrower than the viewport. Use --tiles --tab <id> -o <new-directory> for readable detail.\n")
            }
        }
        if case .pdf(let output) = invocation.output {
            let path = absolute(output)
            guard let base64 = result["dataBase64"]?.stringValue, let data = Data(base64Encoded: base64),
                  data.starts(with: "%PDF-".utf8), var fields = result.objectValue else {
                throw CircaCLIClientError.localFailure("Circa did not return a valid PDF.")
            }
            do { try data.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting) }
            catch { throw CircaCLIClientError.localFailure("Cannot create PDF. Choose an unused, writable path.") }
            fields.removeValue(forKey: "dataBase64")
            fields["path"] = .string(path)
            result = .object(fields)
        }
        writeOutput(formatter.render(invocation, result: result))
    }

    func resolveSocket(_ options: CircaCLIGlobalOptions) throws -> String {
        do {
            let endpoint = try CLIControlSocketLocator.resolveEndpoint(
                socketOverride: options.socket.map(absolute), dataDirOverride: options.dataDir.map(absolute),
                defaultDataRoot: defaultDataRoot, environment: environment, temporaryDirectory: temporaryDirectory)
            return endpoint.socketPath
        } catch let error as CLIControlDiscoveryError {
            switch error {
            case .notRunning, .staleMetadata:
                throw CircaCLIClientError.unreachable(socketPath: expectedSocketPath(options))
            case .insecureMetadata(let detail), .insecureDirectory(let detail):
                throw CircaCLIClientError.insecureDiscovery(detail)
            }
        }
    }

    func expectedSocketPath(_ options: CircaCLIGlobalOptions) -> String {
        let rootPath = [options.dataDir.map(absolute), environment[CLIControlDataDirEnvironmentKey]]
            .compactMap { $0 }.first { !$0.isEmpty }
        let root = rootPath.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? defaultDataRoot
        return CLIControlSocketLocator(dataRoot: root, temporaryDirectory: temporaryDirectory).socketURL.path
    }

    func absolute(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return expanded }
        return URL(fileURLWithPath: currentDirectory, isDirectory: true).appendingPathComponent(expanded).standardizedFileURL.path
    }
}
