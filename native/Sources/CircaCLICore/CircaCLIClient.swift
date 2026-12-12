import CLIControlCore
import Darwin
import Foundation

/// Failures of one CLI session with Circa, each mapped to an exit code.
public enum CircaCLIClientError: Error, Sendable, Equatable {
    /// No socket, a stale socket, or a refused connection: Circa is not running or control is off.
    case unreachable(socketPath: String)
    /// Discovery refused the metadata or its directory (wrong owner, permissions, malformed).
    case insecureDiscovery(String)
    /// Circa closed the connection without answering (peer denied, control turned off).
    case connectionDropped
    /// Circa did not answer before the deadline.
    case timedOut(seconds: Double)
    /// Circa answered with an error.
    case rpc(CLIControlErrorBody)
    /// Circa speaks another protocol version.
    case incompatibleProtocol(server: Int64)
    /// The answer could not be read.
    case protocolViolation(String)
    /// A local file could not be written.
    case localFailure(String)

    public var exitCode: Int32 {
        switch self {
        case .unreachable, .insecureDiscovery, .connectionDropped, .incompatibleProtocol:
            return CircaCLIExitCode.unavailable
        case .rpc(let body):
            switch body.knownCode {
            case .unauthorized, .controlDisabled, .unsupportedProtocol: return CircaCLIExitCode.unavailable
            default: return CircaCLIExitCode.failure
            }
        case .timedOut, .protocolViolation, .localFailure:
            return CircaCLIExitCode.failure
        }
    }

    public var message: String {
        switch self {
        case .unreachable(let path):
            return "Circa is not running or CLI control is disabled (expected socket: \(path)). "
                + "Enable Settings > Advanced > Allow control from the command line."
        case .insecureDiscovery(let detail):
            return "Refusing to use the Circa control socket: \(detail)."
        case .connectionDropped:
            return "Circa closed the connection without answering. The connection may have been denied, "
                + "or control from the command line was turned off."
        case .timedOut(let seconds):
            return "Circa did not answer within \(CircaCLIClient.formatSeconds(seconds)) s (use --timeout to wait longer)."
        case .rpc(let body):
            return "[\(body.code)] \(body.message)"
        case .incompatibleProtocol(let server):
            return "Circa speaks control protocol \(server); this circa command speaks \(CLIControlProtocolVersion). "
                + "Use the circa command bundled with the running app."
        case .protocolViolation(let detail):
            return "Unexpected answer from Circa: \(detail)."
        case .localFailure(let detail):
            return detail
        }
    }
}

/// A blocking NDJSON client over the Unix control socket. One instance serves one connection.
public final class CircaCLIClient {
    public let socketPath: String
    public let timeout: Double
    private var descriptor: Int32 = -1
    private var reader = CLIControlLineReader(maxLineBytes: CLIControlMaxResponseBytes)
    private var pendingLines: [Data] = []
    private var nextID: Int64 = 1
    private let deadline: UInt64

    public init(socketPath: String, timeout: Double) {
        self.socketPath = socketPath
        self.timeout = timeout
        deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, timeout) * 1_000_000_000)
    }

    deinit { close() }

    public func close() {
        if descriptor >= 0 { Darwin.close(descriptor) }
        descriptor = -1
    }

    /// Opens the connection. Any failure here means Circa is not reachable.
    public func connect() throws {
        guard descriptor < 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !pathBytes.isEmpty, pathBytes.count < capacity else { throw CircaCLIClientError.unreachable(socketPath: socketPath) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: pathBytes)
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CircaCLIClientError.unreachable(socketPath: socketPath) }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            Darwin.close(fd)
            throw CircaCLIClientError.unreachable(socketPath: socketPath)
        }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        descriptor = fd
    }

    /// Negotiates the protocol version. Returns the server's hello result.
    @discardableResult
    public func hello(clientVersion: String) throws -> CLIControlJSONValue {
        let result = try call("hello", params: [
            "protocol": .int(Int64(CLIControlProtocolVersion)),
            "client": "circa",
            "clientVersion": .string(clientVersion),
        ])
        if let server = (result["protocol"] ?? result["protocolVersion"])?.intValue, server != Int64(CLIControlProtocolVersion) {
            throw CircaCLIClientError.incompatibleProtocol(server: server)
        }
        return result
    }

    /// Sends one request and waits for its response.
    public func call(_ method: String, params: [String: CLIControlJSONValue]?, onEvent: ((CLIControlJSONValue) throws -> Void)? = nil) throws -> CLIControlJSONValue {
        try connect()
        let id = CLIControlRequestID.int(nextID)
        nextID += 1
        let line: Data
        do {
            line = try CLIControlWire.encodeLine(CLIControlRequest(id: id, method: method, params: params))
        } catch {
            throw CircaCLIClientError.localFailure("Cannot encode the request")
        }
        guard line.count - 1 <= CLIControlMaxRequestBytes else {
            throw CircaCLIClientError.localFailure("The request is larger than \(CLIControlMaxRequestBytes) bytes")
        }
        try send(line)
        while true {
            let responseLine = try readLine()
            let response: CLIControlResponse
            do {
                response = try CLIControlWire.decodeLine(CLIControlResponse.self, from: responseLine)
            } catch {
                throw CircaCLIClientError.protocolViolation("malformed response line")
            }
            // A response without an ID answers a request the server could not parse: ours.
            guard response.id == id || response.id == nil else { continue }
            if let error = response.error { throw CircaCLIClientError.rpc(error) }
            if response.id == nil, method == "tabs.watch", let event = response.result, event["event"] != nil {
                try onEvent?(event)
                continue
            }
            return response.result ?? .null
        }
    }

    private func send(_ data: Data) throws {
        var offset = 0
        while offset < data.count {
            try waitFor(events: Int16(POLLOUT))
            let written = data.withUnsafeBytes { buffer in
                Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if written > 0 {
                offset += written
            } else if written < 0 && (errno == EAGAIN || errno == EINTR) {
                continue
            } else {
                throw CircaCLIClientError.connectionDropped
            }
        }
    }

    private func readLine() throws -> Data {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while pendingLines.isEmpty {
            try waitFor(events: Int16(POLLIN))
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                do {
                    pendingLines += try reader.append(Data(buffer[0..<count]))
                } catch {
                    throw CircaCLIClientError.protocolViolation("response line too long")
                }
            } else if count < 0 && (errno == EAGAIN || errno == EINTR) {
                continue
            } else {
                throw CircaCLIClientError.connectionDropped
            }
        }
        return pendingLines.removeFirst()
    }

    private func waitFor(events: Int16) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw CircaCLIClientError.timedOut(seconds: timeout) }
            let remaining = Int32(min(UInt64(Int32.max), (deadline - now + 999_999) / 1_000_000))
            var poller = pollfd(fd: descriptor, events: events, revents: 0)
            let ready = poll(&poller, 1, remaining)
            if ready > 0 {
                // POLLHUP with pending data still reads the data first; read() then reports EOF.
                return
            }
            if ready < 0 && errno != EINTR { throw CircaCLIClientError.connectionDropped }
        }
    }

    static func formatSeconds(_ seconds: Double) -> String {
        seconds.rounded() == seconds ? String(Int(seconds)) : String(seconds)
    }
}
