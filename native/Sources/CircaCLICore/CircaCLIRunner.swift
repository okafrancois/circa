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
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    public func run(_ arguments: [String]) -> Int32 {
        let parsed: CircaCLIParseResult
        do {
            parsed = try CircaCLIParser.parse(arguments, environment: environment, standardInput: standardInput)
        } catch let error as CircaCLIUsageError {
            writeError("circa: \(error.message)\nRun 'circa --help' for usage.\n")
            return CircaCLIExitCode.unavailable
        } catch {
            writeError("circa: \(error)\n")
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
                    writeError("circa: \(CLIControlUntrustedContent.sanitize(error.message))\n")
                }
                return error.exitCode
            } catch {
                writeError("circa: \(error)\n")
                return CircaCLIExitCode.failure
            }
        }
    }

    func execute(_ invocation: CircaCLIInvocation) throws {
        let socketPath = try resolveSocket(invocation.options)
        let client = CircaCLIClient(socketPath: socketPath, timeout: invocation.options.timeout)
        defer { client.close() }
        try client.connect()
        let hello = try client.hello(clientVersion: version)
        // Earlier v1 servers silently ignore unknown parameters. Never report a successful
        // wait or a filtered inventory unless the running browser supports the condition.
        let condition = ["tabs.wait": "state", "tabs.list": "search"][invocation.method]
        if let condition, invocation.params[condition] != nil {
            let catalog = try client.call("methods", params: ["name": .string(invocation.method)])
            guard catalog["methods"]?[0]?["params"]?["properties"]?[condition] != nil else {
                throw CircaCLIClientError.localFailure("The running Circa does not support \(invocation.method) with \(condition). Update Circa.")
            }
        }
        var result = try client.call(invocation.method, params: invocation.params)
        if invocation.method == "status", var fields = result.objectValue {
            // The client knows which socket it reached; fill in what the app did not report.
            if fields["socket"] == nil { fields["socket"] = .string(socketPath) }
            if fields["protocol"] == nil, let version = hello["protocol"] { fields["protocol"] = version }
            result = .object(fields)
        }
        if case .screenshot(let outputPath, let rawBase64) = invocation.output {
            let path = outputPath.map(absolute) ?? CircaCLIScreenshot.defaultPath(temporaryDirectory: temporaryDirectory)
            result = try CircaCLIScreenshot.save(result, to: path, rawBase64: rawBase64)
        }
        let formatter = CircaCLIFormatter(json: invocation.options.json, makeNonce: makeNonce)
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
