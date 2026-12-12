import BrowserEngine
import Foundation
import OrbitChromiumBridge

extension ChromiumSurface {
    /// Resolve only matched DOM-backed accessibility nodes. Return ordinary refs, never DevTools handles.
    public func cliFindAccessible(role: String, name: String?, limit: Int, firstID: Int, register: String) async throws -> BrowserCLIAXResult? {
        typealias Object = [String: Any]
        let generation = documentGeneration
        func call(_ method: String, _ params: Object) async throws -> Object {
            guard generation == documentGeneration else { throw BrowserEngineError.documentChanged }
            let reply = try await cliCall(method, params) { BrowserCLIControlError.unavailable($0) }
            guard generation == documentGeneration else { throw BrowserEngineError.documentChanged }
            return reply
        }
        let tree = try await call("Page.getFrameTree", [:])
        guard let root = tree["frameTree"] as? Object, let main = root["frame"] as? Object else {
            throw BrowserCLIControlError.unavailable("Cannot inspect the current document")
        }
        let origin = main["securityOrigin"] as? String
        var frames: [String] = []
        var truncated = false
        func visit(_ entry: Object, depth: Int) {
            guard let frame = entry["frame"] as? Object, let id = frame["id"] as? String else { return }
            if depth > 0 {
                guard let origin, origin.hasPrefix("https://") || origin.hasPrefix("http://"),
                      frame["securityOrigin"] as? String == origin, frame["unreachableUrl"] == nil else { return }
            }
            guard depth <= 4, frames.count < 24 else { truncated = true; return }
            frames.append(id)
            for child in entry["childFrames"] as? [Object] ?? [] { visit(child, depth: depth + 1) }
        }
        visit(root, depth: 0)
        var matches: [BrowserCLIAXResult.Match] = []
        var document: String?
        var visited = Set<Int>()
        var attempts = 0
        frameLoop: for (index, frame) in frames.enumerated() {
            let tree = try await call("Accessibility.getFullAXTree", index == 0 ? [:] : ["frameId": frame])
            guard let nodes = tree["nodes"] as? [Object] else {
                throw BrowserCLIControlError.unavailable("Accessibility tree unavailable")
            }
            for node in nodes {
                guard node["ignored"] as? Bool == false,
                      let actual = (node["role"] as? Object)?["value"] as? String,
                      actual.caseInsensitiveCompare(role) == .orderedSame,
                      let backend = node["backendDOMNodeId"] as? Int, visited.insert(backend).inserted else { continue }
                let label = (node["name"] as? Object)?["value"] as? String ?? ""
                guard name == nil || name?.caseInsensitiveCompare(label) == .orderedSame else { continue }
                guard attempts < min(limit, 128) else { truncated = true; break frameLoop }
                let candidate = firstID + attempts
                attempts += 1
                let resolved = try await call("DOM.resolveNode", ["backendNodeId": backend])
                guard let handle = (resolved["object"] as? Object)?["objectId"] as? String else { continue }
                defer {
                    if let data = try? JSONSerialization.data(withJSONObject: ["objectId": handle]) {
                        _ = ACRExecuteDevToolsMethod(token, "Runtime.releaseObject", String(decoding: data, as: UTF8.self))
                    }
                }
                let reply = try await call("Runtime.callFunctionOn", [
                    "objectId": handle, "functionDeclaration": register, "arguments": [["value": candidate]], "returnByValue": true,
                ])
                guard let value = (reply["result"] as? Object)?["value"] as? Object,
                      let ref = value["ref"] as? String, let key = value["generation"] as? String else { continue }
                guard document == nil || document == key else { throw BrowserEngineError.documentChanged }
                document = key
                matches.append(.init(ref: ref, role: actual, name: String(label.prefix(512)), frame: value["frame"] as? String))
            }
        }
        return .init(generation: document, matches: matches, truncated: truncated)
    }
}
