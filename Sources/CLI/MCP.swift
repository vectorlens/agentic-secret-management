import Foundation
import Shared

/// The Model Context Protocol over standard input and output, for clients of the current version and of those
/// that still open with `initialize`. Written by hand because the official SDK brings a web server along.
func serveMCP(unreadIn handedOver: Int32?) -> Never {
    let server = MCPServer()
    let program = OwnProgram()
    var lines = Lines(unreadIn: handedOver)
    while let line = lines.next() {
        if line.isEmpty { continue }
        // Possible at any time, since the server remembers nothing but the calls in progress.
        if let program, server.isIdle, program.isReplaced {
            program.restart(["mcp"], unread: Array(line.utf8) + [10] + lines.unread)
        }
        server.handle(line)
    }
    // The client is gone. Ending the process closes any window that still waits for an answer.
    exit(0)
}

private final class MCPServer {
    private static let current = "2026-07-28"
    private static let older = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let mostCalls = 16

    private struct Message: Decodable {
        var id: JSON?
        var method: String?
        var params: JSON?
    }

    private struct ProtocolError: Error {
        var code: Int
        var message: String
        var data: JSON?
    }

    private let output = NSLock()
    private let state = NSLock()
    private var calls: [JSON: Call] = [:]

    var isIdle: Bool { synced { calls.isEmpty } }

    func handle(_ line: String) {
        guard let message = try? JSONDecoder().decode(Message.self, from: Data(line.utf8)) else {
            return reply(.null, error: ProtocolError(code: -32700, message: "not a JSON-RPC message"))
        }
        guard let method = message.method else { return }
        guard let id = message.id else {
            if method == "notifications/cancelled", let id = message.params?["requestId"] { synced { calls[id] }?.cancel() }
            return
        }
        do {
            let isCurrent = try usesCurrentVersion(message.params)
            switch method {
            case "tools/call": try start(id, message.params ?? [:], isCurrent)
            case "tools/list": reply(id, ["tools": Tools.list], isCurrent, cacheable: true)
            case "server/discover" where isCurrent:
                reply(id, ["supportedVersions": [.string(Self.current)], "capabilities": ["tools": [:]], "instructions": .string(Tools.instructions)], isCurrent, cacheable: true)
            case "initialize" where !isCurrent:
                let asked = message.params?["protocolVersion"]?.string ?? ""
                reply(id, [
                    "protocolVersion": .string(Self.older.contains(asked) ? asked : Self.older[0]), "capabilities": ["tools": [:]],
                    "serverInfo": Self.info, "instructions": .string(Tools.instructions),
                ], isCurrent)
            case "ping" where !isCurrent: reply(id, [:], isCurrent)
            default: throw ProtocolError(code: -32601, message: "there is no method \(method)")
            }
        } catch let error as ProtocolError { reply(id, error: error) } catch { reply(id, error: ProtocolError(code: -32603, message: "internal error")) }
    }

    /// The current version travels with every request; older ones are agreed on once, in `initialize`.
    private func usesCurrentVersion(_ params: JSON?) throws -> Bool {
        guard let version = params?["_meta"]?["io.modelcontextprotocol/protocolVersion"] else { return false }
        guard version.string == Self.current else {
            throw ProtocolError(code: -32022, message: "Unsupported protocol version", data: ["supported": [.string(Self.current)], "requested": version])
        }
        guard params?["_meta"]?["io.modelcontextprotocol/clientCapabilities"] != nil else {
            throw ProtocolError(code: -32602, message: "_meta lacks io.modelcontextprotocol/clientCapabilities")
        }
        return true
    }

    /// On its own thread, since a call can wait minutes for the person while others go on.
    private func start(_ id: JSON, _ params: JSON, _ isCurrent: Bool) throws {
        guard let name = params["name"]?.string else { throw ProtocolError(code: -32602, message: "name is missing") }
        let call = Call()
        let isAccepted = synced {
            guard calls.count < Self.mostCalls, calls[id] == nil else { return false }
            calls[id] = call
            return true
        }
        guard isAccepted else { throw ProtocolError(code: -32603, message: "too many calls at once, or an ID used twice") }
        Thread.detachNewThread { [self] in
            let result = Result { try Tools.run(name, params["arguments"] ?? [:], call) }
            // After the answer, which a restart would otherwise cut off.
            defer { synced { calls[id] = nil } }
            if call.isCancelled { return }
            switch result {
            case .success(nil): reply(id, error: ProtocolError(code: -32602, message: "there is no tool \(name)"))
            case .success(let text?): reply(id, Self.content(text, isError: false), isCurrent)
            case .failure(let error): reply(id, Self.content((error as? Failure ?? .unexpected).message, isError: true), isCurrent)
            }
        }
    }

    private static func content(_ text: String, isError: Bool) -> [String: JSON] {
        ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }

    private static let info: JSON = ["name": .string(Product.command), "title": .string(Product.name), "version": .string(Product.version)]

    private func reply(_ id: JSON, _ result: [String: JSON], _ isCurrent: Bool, cacheable: Bool = false) {
        var result = result
        if isCurrent {
            result["resultType"] = "complete"
            result["_meta"] = ["io.modelcontextprotocol/serverInfo": Self.info]
            // Private, because the instructions name a folder on this Mac.
            if cacheable { (result["ttlMs"], result["cacheScope"]) = (3_600_000, "private") }
        }
        write(["jsonrpc": "2.0", "id": id, "result": .object(result)])
    }

    private func reply(_ id: JSON, error: ProtocolError) {
        var body: [String: JSON] = ["code": .int(error.code), "message": .string(error.message)]
        body["data"] = error.data
        write(["jsonrpc": "2.0", "id": id, "error": .object(body)])
    }

    private func write(_ message: JSON) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let line = try? encoder.encode(message) else { return }
        output.lock()
        defer { output.unlock() }
        if (try? Wire.write(Array(line) + [10], to: 1)) == nil { exit(1) }
    }

    private func synced<T>(_ work: () -> T) -> T {
        state.lock()
        defer { state.unlock() }
        return work()
    }
}
