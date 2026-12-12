import BrowserCore
import Darwin
import Foundation
import os

enum CLIControlServerError: Error, Equatable, CustomStringConvertible {
    case alreadyServing(String)
    case pathTooLong(String)
    case occupied(String)
    case system(String, errno: Int32)

    var description: String {
        switch self {
        case .alreadyServing(let path): "Another Circa instance serves \(path)"
        case .pathTooLong(let path): "Socket path is too long: \(path)"
        case .occupied(let path): "A file that is not a socket exists at \(path)"
        case .system(let call, let code): "\(call) failed: \(String(cString: strerror(code)))"
        }
    }
}

/// The local Unix socket of the command-line control.
///
/// Start-up is race free: the data root is validated, a lockfile is held with `flock`, the socket
/// is bound inside a fresh private directory, restricted to `0600` and renamed into place, and
/// only then is the discovery metadata published. Stop removes the socket only when it is still
/// the very file this server created. The lockfile stays: removing it would let a third process
/// lock a new file at the same path while another still holds the old one.
///
/// Connections waiting for approval and admitted ones have separate limits, so a flood of unknown
/// programs never keeps an admitted client out.
final class CLIControlSocketServer: @unchecked Sendable {
    struct Configuration: Sendable {
        var locator: CLIControlSocketLocator
        var appVersion: String
        var bundleID: String
    }

    /// Decides whether an accepted peer may talk to the server. Runs once per connection.
    typealias Authorizer = @Sendable (CLIControlPeerIdentity) async -> Bool
    typealias Handler = @Sendable (CLIControlRequest) async -> CLIControlResponse
    /// Like `Handler`, with the authenticated peer that sent the request.
    typealias PeerHandler = @Sendable (CLIControlRequest, CLIControlPeerIdentity) async -> CLIControlResponse

    let configuration: Configuration
    private let authorize: Authorizer
    private let handle: PeerHandler
    private let state = OSAllocatedUnfairLock(initialState: State())
    private static let acceptQueueName = "circa.cli-control.accept"
    private let acceptQueue = DispatchQueue(label: CLIControlSocketServer.acceptQueueName)
    private static let log = Logger(subsystem: "local.orbit", category: "cli-control")

    static let maximumAdmittedConnections = 32
    /// Connections being identified or waiting for the user's answer.
    static let maximumPendingConnections = 16

    private struct State {
        var listenFD: Int32 = -1
        var lockFD: Int32 = -1
        var acceptSource: (any DispatchSourceRead)?
        var socketIdentity: (dev: dev_t, ino: ino_t)?
        var connections: [ObjectIdentifier: CLIControlConnection] = [:]
        var admitted: Set<ObjectIdentifier> = []
        var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
        var isRunning = false
        var createdFallbackDirectory: URL?
    }

    convenience init(configuration: Configuration, authorize: @escaping Authorizer, handle: @escaping Handler) {
        self.init(configuration: configuration, authorize: authorize, handleWithPeer: { request, _ in await handle(request) })
    }

    init(configuration: Configuration, authorize: @escaping Authorizer, handleWithPeer: @escaping PeerHandler) {
        self.configuration = configuration
        self.authorize = authorize
        self.handle = handleWithPeer
    }

    deinit { stop() }

    var isRunning: Bool { state.withLock { $0.isRunning } }
    var connectionCount: Int { state.withLock { $0.connections.count } }

    // MARK: Start

    func start() throws {
        guard !isRunning else { return }
        let locator = configuration.locator
        try FileManager.default.createDirectory(at: locator.dataRoot, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try CLIControlSocketLocator.validateSecureParentDirectory(locator.lockURL)

        let lockFD = open(locator.lockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { throw CLIControlServerError.system("open lockfile", errno: errno) }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD)
            throw CLIControlServerError.alreadyServing(locator.dataRoot.path)
        }
        var succeeded = false
        var createdFallback: URL?
        defer {
            if !succeeded {
                flock(lockFD, LOCK_UN)
                close(lockFD)
                if let createdFallback { rmdir(createdFallback.path) }
            }
        }

        let socketPath = locator.socketURL.path
        let parent = locator.socketURL.deletingLastPathComponent()
        if locator.usesFallbackSocket {
            createdFallback = try Self.prepareFallbackDirectory(parent)
        }
        try CLIControlSocketLocator.validateSecureParentDirectory(locator.socketURL)

        // The lock is ours, so a socket left at the path is stale; anything else is not ours to remove.
        var existing = stat()
        if lstat(socketPath, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK else { throw CLIControlServerError.occupied(socketPath) }
            unlink(socketPath)
        }

        var template = Array(parent.appendingPathComponent(".cctl.XXXXXX").path.utf8CString)
        guard let temporaryDirectory = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }).map({ String(cString: $0) })
        else { throw CLIControlServerError.system("mkdtemp", errno: errno) }
        defer { rmdir(temporaryDirectory) }
        chmod(temporaryDirectory, 0o700)
        let temporarySocket = temporaryDirectory + "/s"

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CLIControlServerError.system("socket", errno: errno) }
        var bound = false
        defer {
            if !succeeded {
                close(fd)
                if bound { unlink(temporarySocket) }
            }
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        try Self.withSocketAddress(temporarySocket) { address, length in
            guard bind(fd, address, length) == 0 else { throw CLIControlServerError.system("bind", errno: errno) }
        }
        bound = true
        guard chmod(temporarySocket, 0o600) == 0 else { throw CLIControlServerError.system("chmod", errno: errno) }
        guard listen(fd, 16) == 0 else { throw CLIControlServerError.system("listen", errno: errno) }
        guard rename(temporarySocket, socketPath) == 0 else { throw CLIControlServerError.system("rename", errno: errno) }
        bound = false
        var created = stat()
        guard lstat(socketPath, &created) == 0 else { throw CLIControlServerError.system("lstat", errno: errno) }
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let metadata = CLIControlMetadata(socket: socketPath, pid: getpid(), protocolVersion: CLIControlProtocolVersion,
                                          appVersion: configuration.appVersion, bundleID: configuration.bundleID)
        do { try CLIControlSocketLocator.writeMetadata(metadata, to: locator.metadataURL) }
        catch {
            Self.unlinkIfSame(socketPath, dev: created.st_dev, ino: created.st_ino)
            throw error
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in self?.acceptPending(on: fd) }
        source.setCancelHandler { close(fd) }
        let identity = (created.st_dev, created.st_ino)
        let fallback = createdFallback
        state.withLock {
            $0.listenFD = fd
            $0.lockFD = lockFD
            $0.acceptSource = source
            $0.socketIdentity = identity
            $0.isRunning = true
            $0.createdFallbackDirectory = fallback
        }
        succeeded = true
        source.resume()
        Self.log.notice("CLI control listening")
    }

    /// The fallback socket lives in `<tmp>/circa-ctl-<hash>/`: created `0700` when missing, and
    /// refused when it belongs to someone else or is open to others.
    private static func prepareFallbackDirectory(_ directory: URL) throws -> URL? {
        var info = stat()
        if lstat(directory.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
                throw CLIControlDiscoveryError.insecureDirectory(directory.path)
            }
            return nil
        }
        guard mkdir(directory.path, 0o700) == 0 else { throw CLIControlServerError.system("mkdir", errno: errno) }
        return directory
    }

    static func withSocketAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw CLIControlServerError.pathTooLong(path) }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return try withUnsafePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    // MARK: Stop

    /// Closes the listener and every connection, then removes the metadata and the socket (only
    /// when it is still the file this server created), and unlocks the lockfile.
    func stop() {
        let snapshot = state.withLock { current -> State in
            let previous = current
            current = State()
            return previous
        }
        guard snapshot.isRunning else { return }
        let locator = configuration.locator
        snapshot.acceptSource?.cancel()
        // In-flight requests are abandoned: their tasks are cancelled and their clients see EOF.
        for task in snapshot.tasks.values { task.cancel() }
        for connection in snapshot.connections.values { connection.close() }
        if let metadata = try? CLIControlSocketLocator.readMetadata(at: locator.metadataURL), metadata.pid == getpid() {
            unlink(locator.metadataURL.path)
        }
        if let identity = snapshot.socketIdentity {
            Self.unlinkIfSame(locator.socketURL.path, dev: identity.dev, ino: identity.ino)
        }
        if let directory = snapshot.createdFallbackDirectory { rmdir(directory.path) }
        if snapshot.lockFD >= 0 {
            flock(snapshot.lockFD, LOCK_UN)
            close(snapshot.lockFD)
        }
        Self.log.notice("CLI control stopped")
    }

    /// Removes stale control files left behind after an abrupt exit (crash or SIGTERM) when no
    /// live server owns the lock for this data root.
    static func cleanupStaleFiles(locator: CLIControlSocketLocator) {
        let fm = FileManager.default
        let hasMetadata = fm.fileExists(atPath: locator.metadataURL.path)
        let hasSocket = CLIControlSocketLocator.isSocket(atPath: locator.socketURL.path)
        guard hasMetadata || hasSocket else { return }
        let lockFD = open(locator.lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard lockFD >= 0 else { return }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD)
            return
        }
        defer {
            flock(lockFD, LOCK_UN)
            close(lockFD)
        }
        if hasMetadata, let meta = try? CLIControlSocketLocator.readMetadata(at: locator.metadataURL),
           CLIControlSocketLocator.isProcessAlive(meta.pid) {
            return
        }
        unlink(locator.metadataURL.path)
        var info = stat()
        if lstat(locator.socketURL.path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK {
            unlink(locator.socketURL.path)
        }
    }

    private static func unlinkIfSame(_ path: String, dev: dev_t, ino: ino_t) {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_dev == dev, info.st_ino == ino else { return }
        unlink(path)
    }

    // MARK: Connections

    private func acceptPending(on listenFD: Int32) {
        while true {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let flags = fcntl(client, F_GETFL)
            _ = fcntl(client, F_SETFL, flags | O_NONBLOCK)
            let connection = CLIControlConnection(fd: client)
            let admitted = state.withLock { current -> Bool in
                guard current.isRunning,
                      current.connections.count - current.admitted.count < Self.maximumPendingConnections else { return false }
                current.connections[ObjectIdentifier(connection)] = connection
                return true
            }
            guard admitted else { connection.close(); continue }
            serve(connection)
        }
    }

    private func serve(_ connection: CLIControlConnection) {
        let authorize = authorize
        let handle = handle
        let key = ObjectIdentifier(connection)
        let cancelRequest: @Sendable () -> Void = { [weak self] in self?.cancelTask(of: key) }
        let task = Task.detached { [weak self] in
            defer { self?.finish(connection) }
            let peer: CLIControlPeerIdentity
            do { peer = try CLIControlPeerAuthenticator.inspect(socket: connection.fd) }
            catch { return }
            let accepted = await Self.whileConnected(connection, onDisconnect: cancelRequest) { await authorize(peer) }
            guard !Task.isCancelled else { return }
            guard accepted, self?.admit(connection) == true else {
                if let line = try? CLIControlWire.encodeLine(CLIControlResponse.failure(id: nil, .unauthorized, "Connection refused")) {
                    await connection.write(line)
                }
                return
            }
            var reader = CLIControlLineReader(maxLineBytes: CLIControlMaxRequestBytes)
            for await chunk in connection.chunks() {
                defer { connection.didConsume(chunk.count) }
                let lines: [Data]
                do { lines = try reader.append(chunk) }
                catch {
                    if let line = try? CLIControlWire.encodeLine(CLIControlResponse.failure(id: nil, .invalidRequest, "Request too large")) {
                        await connection.write(line)
                    }
                    return
                }
                for line in lines where !line.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) {
                    let response: CLIControlResponse
                    guard !Task.isCancelled else { return }
                    switch CLIControlWire.decodeRequest(line) {
                    case .request(let request):
                        // Same task: cancelled by stop() and when the client goes away.
                        response = await Self.whileConnected(connection, onDisconnect: cancelRequest) {
                            await CLIControlStream.$emit.withValue({ event in
                                guard let line = Self.encode(.init(id: nil, result: event)) else { return false }
                                return await connection.write(line, timeout: .seconds(2))
                            }) { await handle(request, peer) }
                        }
                    case .rejected(let rejection): response = rejection
                    }
                    guard !Task.isCancelled, let encoded = Self.encode(response), await connection.write(encoded) else { return }
                }
            }
        }
        let isCurrent = state.withLock { current -> Bool in
            guard current.connections[key] != nil else { return false }
            current.tasks[key] = task
            return true
        }
        // Already finished, or dropped by a stop() that could not see the task yet.
        if !isCurrent { task.cancel() }
    }

    private func cancelTask(of key: ObjectIdentifier) {
        state.withLock { $0.tasks[key] }?.cancel()
    }

    private func admit(_ connection: CLIControlConnection) -> Bool {
        state.withLock { current in
            guard current.connections[ObjectIdentifier(connection)] != nil,
                  current.admitted.count < Self.maximumAdmittedConnections else { return false }
            current.admitted.insert(ObjectIdentifier(connection))
            return true
        }
    }

    /// Runs `body` while checking that the client is still there.
    private static func whileConnected<Value: Sendable>(
        _ connection: CLIControlConnection, onDisconnect: @escaping @Sendable () -> Void, _ body: () async -> Value
    ) async -> Value {
        let watcher = Task.detached(priority: .utility) {
            while true {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard connection.isPeerConnected else { return onDisconnect() }
            }
        }
        defer { watcher.cancel() }
        return await body()
    }

    /// Encodes a response, replacing one that cannot be encoded or is too large with an error.
    static func encode(_ response: CLIControlResponse) -> Data? {
        if let data = try? CLIControlWire.encodeLine(response), data.count <= CLIControlMaxResponseBytes + 1 { return data }
        return try? CLIControlWire.encodeLine(CLIControlResponse.failure(id: response.id, .internalError, "Response too large or not encodable"))
    }

    private func finish(_ connection: CLIControlConnection) {
        connection.close()
        state.withLock {
            _ = $0.connections.removeValue(forKey: ObjectIdentifier(connection))
            _ = $0.tasks.removeValue(forKey: ObjectIdentifier(connection))
            $0.admitted.remove(ObjectIdentifier(connection))
        }
    }
}

/// One accepted client. Reads arrive through a dispatch source that pauses while too many bytes wait
/// for the server; writes wait for buffer space with `poll` and give up after a timeout, so a
/// stalled client cannot pin a thread forever.
final class CLIControlConnection: @unchecked Sendable {
    let fd: Int32
    /// Bytes read but not consumed yet before reading pauses. Leaves room for the longest request.
    static let maximumPendingBytes = 2 * CLIControlMaxRequestBytes
    private static let queueName = "circa.cli-control.connection"
    private let queue = DispatchQueue(label: CLIControlConnection.queueName)

    private struct State {
        var closed = false
        var source: (any DispatchSourceRead)?
        var isPaused = false
        var pendingBytes = 0
    }
    private let lock = OSAllocatedUnfairLock(uncheckedState: State())

    init(fd: Int32) { self.fd = fd }

    var pendingBytes: Int { lock.withLockUnchecked { $0.pendingBytes } }

    /// False once the client closed its end or the connection was closed here. Unread data does not
    /// hide a departed client.
    var isPeerConnected: Bool {
        // Closing takes the lock first, so the descriptor is valid in here.
        lock.withLockUnchecked { state in
            guard !state.closed else { return false }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&descriptor, 1, 0) > 0 else { return true }
            return descriptor.revents & Int16(POLLHUP | POLLERR | POLLNVAL) == 0
        }
    }

    /// Incoming bytes until the peer closes, an error occurs or the connection is closed. The
    /// consumer reports each chunk it is done with to `didConsume`.
    func chunks() -> AsyncStream<Data> {
        AsyncStream { continuation in
            let started = lock.withLockUnchecked { state -> Bool in
                guard !state.closed else { return false }
                let fd = fd
                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                source.setEventHandler { [weak self] in
                    var buffer = [UInt8](repeating: 0, count: 65_536)
                    while let self {
                        let count = read(fd, &buffer, buffer.count)
                        if count > 0 {
                            let paused = didReceive(count)
                            continuation.yield(Data(buffer[0..<count]))
                            if paused { return }
                            continue
                        }
                        if count < 0, errno == EAGAIN || errno == EINTR { return }
                        continuation.finish()
                        close()
                        return
                    }
                }
                source.setCancelHandler {
                    continuation.finish()
                    Darwin.close(fd)
                }
                state.source = source
                source.resume()
                return true
            }
            guard started else { continuation.finish(); return }
            continuation.onTermination = { [weak self] _ in self?.close() }
        }
    }

    /// True when reading paused until the server catches up.
    private func didReceive(_ count: Int) -> Bool {
        lock.withLockUnchecked { state in
            state.pendingBytes += count
            guard state.pendingBytes >= Self.maximumPendingBytes, !state.closed, !state.isPaused, let source = state.source else {
                return false
            }
            state.isPaused = true
            source.suspend()
            return true
        }
    }

    func didConsume(_ count: Int) {
        lock.withLockUnchecked { state in
            state.pendingBytes -= count
            guard state.isPaused, state.pendingBytes < Self.maximumPendingBytes / 2 else { return }
            state.isPaused = false
            state.source?.resume()
        }
    }

    /// Writes every byte; false when the peer is gone, the connection closed or the write timed out.
    @discardableResult
    func write(_ data: Data, timeout: Duration = .seconds(30)) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: writeAll(data, timeout: timeout))
            }
        }
    }

    private func writeAll(_ data: Data, timeout: Duration) -> Bool {
        guard !lock.withLockUnchecked({ $0.closed }) else { return false }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base + offset, raw.count - offset)
                if written > 0 { offset += written; continue }
                guard written < 0, errno == EAGAIN || errno == EINTR else { return false }
                let remaining = ContinuousClock.now.duration(to: deadline)
                guard remaining > .zero else { return false }
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let milliseconds = Int32(min(1_000, max(1, remaining.components.seconds * 1_000)))
                _ = poll(&descriptor, 1, milliseconds)
            }
            return true
        }
    }

    /// Idempotent. The client sees the end at once; the descriptor itself is closed on the
    /// connection's queue, after any write that still uses it.
    func close() {
        lock.withLockUnchecked { state in
            guard !state.closed else { return }
            state.closed = true
            shutdown(fd, SHUT_RDWR)
            guard let source = state.source else {
                let fd = fd
                queue.async { Darwin.close(fd) }
                return
            }
            source.cancel()
            // A suspended source never delivers its cancellation.
            if state.isPaused { state.isPaused = false; source.resume() }
            state.source = nil
        }
    }
}

enum CLIControlStream {
    @TaskLocal static var emit: (@Sendable (CLIControlJSONValue) async -> Bool)?
}
