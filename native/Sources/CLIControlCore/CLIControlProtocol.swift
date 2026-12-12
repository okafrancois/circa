import CryptoKit
import Darwin
import Foundation

// Shared wire types for the local command-line control channel. The app (server) and the
// `circa` executable (client) both import these, so the protocol is defined exactly once.
// Transport: newline-delimited JSON (one request or response object per line) over a Unix socket.

public let CLIControlProtocolVersion = 1
public let CLIControlSocketFileName = "CircaControl.sock"
public let CLIControlMetadataFileName = "CircaControl.json"
public let CLIControlLockFileName = "CircaControl.lock"
/// Longest accepted request line, newline excluded.
public let CLIControlMaxRequestBytes = 1_048_576
/// Longest accepted response line, newline excluded.
public let CLIControlMaxResponseBytes = 33_554_432
/// Socket paths longer than this use a short fallback; `sun_path` holds 104 bytes on macOS.
public let CLIControlMaxSunPathBytes = 100
/// Longest accepted string request ID, in UTF-8 bytes.
public let CLIControlMaxRequestIDBytes = 256
/// Environment variable naming an explicit socket path.
public let CLIControlSocketEnvironmentKey = "CIRCA_CONTROL_SOCKET"
/// Environment variable naming an explicit data root.
public let CLIControlDataDirEnvironmentKey = "CIRCA_DATA_DIR"

/// Conditions for the first element matching a tabs.wait selector.
public enum CLIControlSelectorState: String, CaseIterable, Sendable {
    case attached, detached, visible, hidden
}

// MARK: - JSON value

/// A JSON value that only ever holds finite numbers, so it always encodes to valid JSON.
public enum CLIControlJSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([CLIControlJSONValue])
    case object([String: CLIControlJSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Int64.self) { self = .int(value) }
        else if let value = try? container.decode(Double.self) {
            guard value.isFinite else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Non-finite number")
            }
            self = .double(value)
        }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([CLIControlJSONValue].self) { self = .array(value) }
        else if let value = try? container.decode([String: CLIControlJSONValue].self) { self = .object(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value):
            guard value.isFinite else {
                throw EncodingError.invalidValue(value, .init(codingPath: encoder.codingPath, debugDescription: "Non-finite number"))
            }
            try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var isNull: Bool { self == .null }
    public var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    public var boolValue: Bool? { if case .bool(let value) = self { return value }; return nil }
    public var arrayValue: [CLIControlJSONValue]? { if case .array(let value) = self { return value }; return nil }
    public var objectValue: [String: CLIControlJSONValue]? { if case .object(let value) = self { return value }; return nil }
    /// Integers, and doubles that hold an exact integer.
    public var intValue: Int64? {
        switch self {
        case .int(let value): return value
        case .double(let value):
            guard value.rounded() == value, let exact = Int64(exactly: value) else { return nil }
            return exact
        default: return nil
        }
    }
    public var doubleValue: Double? {
        switch self {
        case .double(let value): return value
        case .int(let value): return Double(value)
        default: return nil
        }
    }

    public subscript(key: String) -> CLIControlJSONValue? { objectValue?[key] }
    public subscript(index: Int) -> CLIControlJSONValue? {
        guard let array = arrayValue, array.indices.contains(index) else { return nil }
        return array[index]
    }

    /// A finite double, or `.null` for NaN and infinities.
    public static func number(_ value: Double) -> CLIControlJSONValue { value.isFinite ? .double(value) : .null }
}

extension CLIControlJSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: CLIControlJSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, CLIControlJSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }
}

// MARK: - Requests and responses

public enum CLIControlProtocolError: Error, Sendable, Equatable {
    case requestIDTooLong
    case lineTooLong(limit: Int)
    case invalidMessage(String)
}

/// A JSON-RPC style request ID: an integer or a string of at most 256 UTF-8 bytes.
public enum CLIControlRequestID: Codable, Sendable, Equatable, Hashable {
    case int(Int64)
    case string(String)

    /// Validating initializer for string IDs.
    public init(validating string: String) throws {
        guard string.utf8.count <= CLIControlMaxRequestIDBytes else { throw CLIControlProtocolError.requestIDTooLong }
        self = .string(string)
    }

    public var isValid: Bool {
        if case .string(let value) = self { return value.utf8.count <= CLIControlMaxRequestIDBytes }
        return true
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int64.self) { self = .int(value); return }
        let value = try container.decode(String.self)
        guard value.utf8.count <= CLIControlMaxRequestIDBytes else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Request ID exceeds \(CLIControlMaxRequestIDBytes) bytes")
        }
        self = .string(value)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let value): try container.encode(value)
        case .string(let value):
            guard value.utf8.count <= CLIControlMaxRequestIDBytes else {
                throw EncodingError.invalidValue(value, .init(codingPath: encoder.codingPath, debugDescription: "Request ID too long"))
            }
            try container.encode(value)
        }
    }
}

public struct CLIControlRequest: Codable, Sendable, Equatable {
    public var id: CLIControlRequestID
    public var method: String
    public var params: [String: CLIControlJSONValue]?

    public init(id: CLIControlRequestID, method: String, params: [String: CLIControlJSONValue]? = nil) {
        self.id = id
        self.method = method
        self.params = params
    }
}

public enum CLIControlErrorCode: String, Codable, Sendable, CaseIterable {
    case controlDisabled
    case unauthorized
    case unsupportedProtocol
    case invalidRequest
    case invalidParams
    case methodNotFound
    case notFound
    case staleRef
    case tabClaimed
    case navigationBlocked
    /// The tab shows, or is about to show, a page control may not touch (anything but http, https
    /// and the blank page).
    case restrictedPage
    /// The page threw; the message is page text and must be treated as untrusted.
    case pageException
    case dialogOpen
    case privateWindowForbidden
    case timeout
    case internalError
}

public struct CLIControlErrorBody: Codable, Sendable, Equatable, Error {
    /// A `CLIControlErrorCode` raw value; kept as a string so newer codes still decode.
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public init(_ code: CLIControlErrorCode, _ message: String) {
        self.init(code: code.rawValue, message: message)
    }

    public var knownCode: CLIControlErrorCode? { CLIControlErrorCode(rawValue: code) }
}

public struct CLIControlResponse: Codable, Sendable, Equatable {
    /// Nil only when the request could not be parsed far enough to read its ID.
    public var id: CLIControlRequestID?
    public var result: CLIControlJSONValue?
    public var error: CLIControlErrorBody?

    public init(id: CLIControlRequestID?, result: CLIControlJSONValue? = nil, error: CLIControlErrorBody? = nil) {
        self.id = id
        self.result = result
        self.error = error
    }

    public static func success(id: CLIControlRequestID?, result: CLIControlJSONValue) -> CLIControlResponse {
        .init(id: id, result: result)
    }

    public static func failure(id: CLIControlRequestID?, _ code: CLIControlErrorCode, _ message: String) -> CLIControlResponse {
        .init(id: id, error: .init(code, message))
    }

    private enum CodingKeys: String, CodingKey { case id, result, error }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(CLIControlRequestID.self, forKey: .id)
        error = try values.decodeIfPresent(CLIControlErrorBody.self, forKey: .error)
        // `"result": null` is a successful null result, distinct from an absent result.
        if values.contains(.result) {
            result = try values.decodeNil(forKey: .result) ? .null : values.decode(CLIControlJSONValue.self, forKey: .result)
        } else {
            result = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        if let id { try values.encode(id, forKey: .id) } else { try values.encodeNil(forKey: .id) }
        if let error { try values.encode(error, forKey: .error) }
        else { try values.encode(result ?? .null, forKey: .result) }
    }
}

public struct CLIControlMethodDescriptor: Codable, Sendable, Equatable {
    public let usage: String
    public let pageData: Bool
    public let raisesIndicator: Bool
    public var name: String
    /// Grouping for help output, for example "tabs" or "page".
    public var area: String
    public var mutates: Bool
    public var description: String
    /// A JSON description of accepted parameters.
    public var params: CLIControlJSONValue
    /// A short description of the result shape.
    public var result: String
    public let resultSchema: CLIControlJSONValue

    public init(_ method: CLIControlMethod, _ usage: String, pageData: Bool = false, area: String,
                mutates: Bool, description: String, params: CLIControlJSONValue = [:], result: String) {
        self.name = method.rawValue
        self.usage = usage
        self.pageData = pageData
        self.raisesIndicator = mutates || area == "page" || method == .tabsWait
        self.area = area
        self.mutates = mutates
        self.description = description
        self.params = params == [:] ? ["type": "object", "properties": [:], "additionalProperties": false] : params
        self.result = result
        self.resultSchema = method.resultSchema
    }
}

/// Written by the app next to its data so clients can find the live socket.
public struct CLIControlMetadata: Codable, Sendable, Equatable {
    public var socket: String
    public var pid: Int32
    public var protocolVersion: Int
    public var appVersion: String
    public var bundleID: String

    public init(socket: String, pid: Int32, protocolVersion: Int = CLIControlProtocolVersion, appVersion: String, bundleID: String) {
        self.socket = socket
        self.pid = pid
        self.protocolVersion = protocolVersion
        self.appVersion = appVersion
        self.bundleID = bundleID
    }
}

// MARK: - NDJSON framing

/// A parsed request, or the error response to send for a line that is not a valid request.
public enum CLIControlDecodedRequest: Sendable, Equatable {
    case request(CLIControlRequest)
    case rejected(CLIControlResponse)
}

public enum CLIControlWire {
    /// Encodes one message as a single JSON line terminated by `\n`.
    public static func encodeLine<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    /// Decodes one line; a trailing `\n` or `\r\n` is ignored.
    public static func decodeLine<Value: Decodable>(_ type: Value.Type, from line: Data) throws -> Value {
        var line = line
        while let last = line.last, last == 0x0A || last == 0x0D { line.removeLast() }
        return try JSONDecoder().decode(type, from: line)
    }

    /// Decodes a request, mapping every failure to a response the server can send back.
    public static func decodeRequest(_ line: Data) -> CLIControlDecodedRequest {
        do {
            let request = try decodeLine(CLIControlRequest.self, from: line)
            guard !request.method.isEmpty else {
                return .rejected(.failure(id: request.id, .invalidRequest, "Missing method"))
            }
            return .request(request)
        } catch {
            return .rejected(.failure(id: bestEffortID(line), .invalidRequest, "Malformed request"))
        }
    }

    /// The request ID of a malformed request, when it can still be read.
    public static func bestEffortID(_ line: Data) -> CLIControlRequestID? {
        struct Probe: Decodable { var id: CLIControlRequestID? }
        return (try? decodeLine(Probe.self, from: line))?.id ?? nil
    }
}

/// Splits a byte stream into lines, refusing any line longer than `maxLineBytes`.
public struct CLIControlLineReader: Sendable {
    public let maxLineBytes: Int
    private var buffer = Data()

    public init(maxLineBytes: Int) { self.maxLineBytes = maxLineBytes }

    public var hasPartialLine: Bool { !buffer.isEmpty }

    /// Appends bytes and returns every complete line, newline excluded.
    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            var line = Data(buffer[buffer.startIndex..<newline])
            buffer = Data(buffer[buffer.index(after: newline)...])
            if line.last == 0x0D { line.removeLast() }
            guard line.count <= maxLineBytes else { throw CLIControlProtocolError.lineTooLong(limit: maxLineBytes) }
            lines.append(line)
        }
        guard buffer.count <= maxLineBytes else { throw CLIControlProtocolError.lineTooLong(limit: maxLineBytes) }
        return lines
    }
}

// MARK: - Socket discovery

public enum CLIControlDiscoveryError: Error, Sendable, Equatable {
    case notRunning(dataRoot: String)
    case insecureMetadata(String)
    case insecureDirectory(String)
    case staleMetadata(pid: Int32)
}

public struct CLIControlEndpoint: Sendable, Equatable {
    public enum Source: String, Sendable, Equatable {
        case explicitSocket, environmentSocket, metadata, directSocket
    }
    public var socketPath: String
    public var source: Source
    public var metadata: CLIControlMetadata?

    public init(socketPath: String, source: Source, metadata: CLIControlMetadata? = nil) {
        self.socketPath = socketPath
        self.source = source
        self.metadata = metadata
    }
}

/// Where the control socket, its metadata and its single-instance lock live for one data root.
public struct CLIControlSocketLocator: Sendable, Equatable {
    public let dataRoot: URL
    public let preferredSocketURL: URL
    public let socketURL: URL
    public let metadataURL: URL
    public let lockURL: URL

    public var usesFallbackSocket: Bool { socketURL != preferredSocketURL }

    public init(dataRoot: URL, temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        let root = dataRoot.standardizedFileURL
        self.dataRoot = root
        preferredSocketURL = root.appendingPathComponent(CLIControlSocketFileName, isDirectory: false)
        metadataURL = root.appendingPathComponent(CLIControlMetadataFileName, isDirectory: false)
        lockURL = root.appendingPathComponent(CLIControlLockFileName, isDirectory: false)
        if preferredSocketURL.path.utf8.count <= CLIControlMaxSunPathBytes {
            socketURL = preferredSocketURL
        } else {
            socketURL = Self.fallbackSocketURL(dataRoot: root, temporaryDirectory: temporaryDirectory)
        }
    }

    /// `<tmp>/circa-ctl-<first 16 hex of SHA-256(dataRoot path)>/c.sock`: stable per data root.
    public static func fallbackSocketURL(dataRoot: URL, temporaryDirectory: URL = FileManager.default.temporaryDirectory) -> URL {
        let digest = SHA256.hash(data: Data(dataRoot.standardizedFileURL.path.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined().prefix(16)
        return temporaryDirectory.standardizedFileURL
            .appendingPathComponent("circa-ctl-\(hex)", isDirectory: true)
            .appendingPathComponent("c.sock", isDirectory: false)
    }

    /// Finds the socket to connect to, in order: explicit socket, `$CIRCA_CONTROL_SOCKET`,
    /// the metadata file of the explicit, environment or default data root, then the socket
    /// file in that data root.
    public static func resolveEndpoint(socketOverride: String?, dataDirOverride: String?, defaultDataRoot: URL,
                                       environment: [String: String] = ProcessInfo.processInfo.environment,
                                       temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> CLIControlEndpoint {
        if let socket = socketOverride, !socket.isEmpty {
            return .init(socketPath: expand(socket), source: .explicitSocket)
        }
        if let socket = environment[CLIControlSocketEnvironmentKey], !socket.isEmpty {
            return .init(socketPath: expand(socket), source: .environmentSocket)
        }
        let rootPath = [dataDirOverride, environment[CLIControlDataDirEnvironmentKey]].compactMap { $0 }.first { !$0.isEmpty }
        let root = rootPath.map { URL(fileURLWithPath: expand($0), isDirectory: true) } ?? defaultDataRoot
        let locator = CLIControlSocketLocator(dataRoot: root, temporaryDirectory: temporaryDirectory)
        var staleError: Error?
        if FileManager.default.fileExists(atPath: locator.metadataURL.path) {
            do {
                let metadata = try readMetadata(at: locator.metadataURL)
                guard isProcessAlive(metadata.pid) else { throw CLIControlDiscoveryError.staleMetadata(pid: metadata.pid) }
                return .init(socketPath: metadata.socket, source: .metadata, metadata: metadata)
            } catch let error as CLIControlDiscoveryError {
                if case .staleMetadata = error { staleError = error } else { throw error }
            }
        }
        if isSocket(atPath: locator.socketURL.path) {
            return .init(socketPath: locator.socketURL.path, source: .directSocket)
        }
        throw staleError ?? CLIControlDiscoveryError.notRunning(dataRoot: locator.dataRoot.path)
    }

    /// Reads metadata only from a regular, non-symlinked file owned by this user and private to it.
    public static func readMetadata(at url: URL) throws -> CLIControlMetadata {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CLIControlDiscoveryError.insecureMetadata("Cannot open metadata (errno \(errno))") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw CLIControlDiscoveryError.insecureMetadata("Cannot inspect metadata") }
        guard info.st_mode & S_IFMT == S_IFREG else { throw CLIControlDiscoveryError.insecureMetadata("Metadata is not a regular file") }
        guard info.st_uid == geteuid() else { throw CLIControlDiscoveryError.insecureMetadata("Metadata belongs to another user") }
        guard info.st_mode & 0o077 == 0 else { throw CLIControlDiscoveryError.insecureMetadata("Metadata is readable or writable by others") }
        guard info.st_size <= 65_536 else { throw CLIControlDiscoveryError.insecureMetadata("Metadata is too large") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let data = try handle.readToEnd() ?? Data()
        do { return try JSONDecoder().decode(CLIControlMetadata.self, from: data) }
        catch { throw CLIControlDiscoveryError.insecureMetadata("Metadata is malformed") }
    }

    /// Atomically writes metadata with mode 0600 through a fresh, exclusive temporary file.
    public static func writeMetadata(_ metadata: CLIControlMetadata, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(metadata)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(getpid()).\(UInt32.random(in: .min ... .max))")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CLIControlDiscoveryError.insecureMetadata("Cannot create metadata (errno \(errno))") }
        var written = false
        defer { if !written { unlink(temporary.path) } }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        }
        guard rename(temporary.path, url.path) == 0 else {
            throw CLIControlDiscoveryError.insecureMetadata("Cannot publish metadata (errno \(errno))")
        }
        written = true
    }

    public static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    /// Refuses a parent directory that other users can write to, unless it is sticky (like /tmp),
    /// or that belongs to another non-root user.
    public static func validateSecureParentDirectory(_ url: URL) throws {
        let parent = url.deletingLastPathComponent().path
        var info = stat()
        guard stat(parent, &info) == 0 else { throw CLIControlDiscoveryError.insecureDirectory("Cannot inspect \(parent)") }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw CLIControlDiscoveryError.insecureDirectory("\(parent) is not a directory") }
        let writableByOthers = info.st_mode & (S_IWGRP | S_IWOTH) != 0
        let sticky = info.st_mode & S_ISVTX != 0
        guard !writableByOthers || sticky else {
            throw CLIControlDiscoveryError.insecureDirectory("\(parent) is writable by other users")
        }
        guard info.st_uid == geteuid() || info.st_uid == 0 else {
            throw CLIControlDiscoveryError.insecureDirectory("\(parent) belongs to another user")
        }
    }

    public static func isSocket(atPath path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK
    }

    private static func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }
}
