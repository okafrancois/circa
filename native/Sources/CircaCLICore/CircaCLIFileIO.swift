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

/// Write one tile at a time, keeping both resident memory and socket messages bounded.
/// Publish the directory atomically only after the last PNG and manifest are complete.
enum CircaCLIScreenshotTiles {
    typealias JSON = CLIControlJSONValue

    static func save(to path: String, request: (Int64, String?) throws -> JSON) throws -> JSON {
        let destination = URL(fileURLWithPath: path, isDirectory: true)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".circa-\(UUID().uuidString)", isDirectory: true)
        let failure = CircaCLIClientError.localFailure("Choose a new directory in a writable folder for the tiled screenshot.")
        guard !path.utf8.contains(0), !FileManager.default.fileExists(atPath: path), mkdir(staging.path, 0o700) == 0 else {
            throw failure
        }
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: staging) } }

        var rows: [JSON] = []
        var source: String?, id: String?
        var width = 0, height = 0, count = 1, bytes: Int64 = 0
        while rows.count < count {
            try autoreleasepool {
                let index = Int64(rows.count)
                let reply = try request(index, source)
                guard let token = reply["tileSource"]?.stringValue, !token.isEmpty, let tab = reply["id"]?.stringValue,
                      let w = reply["pageWidth"]?.intValue, let h = reply["pageHeight"]?.intValue,
                      let region = CLIControlTileRegion(pageWidth: Int(w), pageHeight: Int(h), index: rows.count),
                      index == 0 || (source == token && id == tab && width == region.pageWidth && height == region.pageHeight),
                      reply["tileIndex"]?.intValue == index, reply["tileCount"]?.intValue == Int64(region.count),
                      reply["x"]?.intValue == Int64(region.x), reply["y"]?.intValue == Int64(region.y),
                      reply["width"]?.intValue == Int64(region.width), reply["height"]?.intValue == Int64(region.height),
                      let encoded = reply["dataBase64"]?.stringValue, let data = Data(base64Encoded: encoded),
                      data.starts(with: CircaCLIScreenshot.pngSignature), data.count >= 24,
                      data[16..<20].reduce(0, { $0 * 256 + Int($1) }) == region.width,
                      data[20..<24].reduce(0, { $0 * 256 + Int($1) }) == region.height else {
                    throw CircaCLIClientError.protocolViolation("inconsistent screenshot tile or changed document")
                }
                id = tab
                source = token
                width = region.pageWidth
                height = region.pageHeight
                count = region.count
                let name = String(format: "tile-%04d.png", rows.count + 1)
                try data.write(to: staging.appendingPathComponent(name), options: .withoutOverwriting)
                rows.append(["file": .string(name), "x": .int(Int64(region.x)), "y": .int(Int64(region.y)),
                             "width": .int(Int64(region.width)), "height": .int(Int64(region.height))])
                bytes += Int64(data.count)
            }
        }
        let manifest: JSON = ["pageWidth": .int(Int64(width)), "pageHeight": .int(Int64(height)),
                              "tileCount": .int(Int64(count)), "tiles": .array(rows)]
        try CLIControlWire.encodeLine(manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .withoutOverwriting)
        guard renamex_np(staging.path, destination.path, UInt32(RENAME_EXCL)) == 0 else { throw failure }
        published = true
        return ["id": .string(id ?? ""), "path": .string(destination.path), "tileCount": .int(Int64(count)),
                "pageWidth": .int(Int64(width)), "pageHeight": .int(Int64(height)), "byteCount": .int(bytes)]
    }
}
