import CLIControlCore
import Darwin
import Foundation

enum CircaCLIFileInput {
    static func read(_ path: String) throws -> Data {
        let failure = CircaCLIClientError.localFailure("Choose a readable regular file of at most 512 KiB. Symbolic links are refused.")
        guard !path.utf8.contains(0) else { throw failure }
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw failure }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 524288 else { throw failure }
        let data = try handle.read(upToCount: 524289) ?? Data()
        guard data.count == info.st_size else { throw failure }
        return data
    }
}

/// Persist only the event vocabulary. The tab summary includes addresses and titles
/// and must never be copied into a diagnostic export.
final class CircaCLITrace {
    private let file: FileHandle
    private let start = DispatchTime.now().uptimeNanoseconds
    private(set) var count: Int64 = 0

    init(path: String) throws {
        let fd = open(path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CircaCLIClientError.localFailure("Choose a new, writable trace file.") }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func append(_ value: CLIControlJSONValue) throws {
        typealias J = CLIControlJSONValue
        func project(_ item: J, _ fields: Set<String>) -> [String: J] {
            (item.objectValue ?? [:]).filter { fields.contains($0.key) }
        }
        var row = project(value, ["event", "navigation", "sequence", "source", "dropped", "loading", "live"])
        row["elapsedMs"] = .int(Int64((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000))
        if let network = value["network"] { row["network"] = .object(project(network, ["phase", "request", "type", "status"])) }
        if let console = value["console"] { row["console"] = .object(project(console, ["level"])) }
        if let transfers = value["downloads"]?.arrayValue {
            row["downloads"] = .array(transfers.map { .object(project($0, ["state", "receivedBytes", "totalBytes"])) })
        }
        try file.write(contentsOf: CLIControlWire.encodeLine(J.object(row)))
        count += 1
    }

    func finish() throws {
        try file.synchronize()
        try file.close()
    }
}
