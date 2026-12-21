import Foundation

/// MCP (Model Context Protocol) server over stdio: newline-delimited JSON-RPC 2.0.
/// stdout carries protocol messages only; every log line goes to stderr.
final class MCPServer: @unchecked Sendable {
    static let latestProtocol = "2025-06-18"
    static let supportedProtocols: Set<String> = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let writer = MessageWriter()
    private let inFlight = InFlight()
    private let apiLock = NSLock()
    private var cachedAPI: LocalAPI?
    private(set) var clientName = "client"

    // MARK: Run loop

    func run() async -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        log("Master Downloader MCP server \(CLIInfo.version) ready (protocol \(Self.latestProtocol)); waiting for JSON-RPC on stdin")
        var buffer: [UInt8] = []
        buffer.reserveCapacity(4096)
        do {
            for try await byte in FileHandle.standardInput.bytes {
                if byte == 0x0A {
                    receive(buffer)
                    buffer.removeAll(keepingCapacity: true)
                } else {
                    buffer.append(byte)
                }
            }
            if !buffer.isEmpty { receive(buffer) }
        } catch {
            log("stdin error: \(error.localizedDescription)")
        }
        await inFlight.waitForAll()
        log("stdin closed; exiting")
        return ExitCode.ok
    }

    private func receive(_ bytes: [UInt8]) {
        let data = Data(bytes)
        guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return }
        let message: JSON
        do {
            message = try JSON.parse(text)
        } catch {
            log("parse error: \(text.prefix(200))")
            writer.send(Self.errorResponse(id: .null, code: -32700, message: "Parse error: invalid JSON"))
            return
        }

        if case .array(let batch) = message {
            guard !batch.isEmpty else {
                writer.send(Self.errorResponse(id: .null, code: -32600, message: "Invalid Request: empty batch"))
                return
            }
            inFlight.start(key: nil) { [self] in
                var responses: [JSON] = []
                for m in batch {
                    if let r = await self.handle(m) { responses.append(r) }
                }
                if !responses.isEmpty { self.writer.send(.array(responses)) }
            }
            return
        }

        let key = message["id"].map { $0.serialized() }
        let isRequest = message["method"] != nil && message["id"] != nil
        inFlight.start(key: isRequest ? key : nil) { [self] in
            if let response = await self.handle(message), !Task.isCancelled {
                self.writer.send(response)
            }
        }
    }

    // MARK: Dispatch

    func handle(_ message: JSON) async -> JSON? {
        guard case .object(let msg) = message else {
            return Self.errorResponse(id: .null, code: -32600, message: "Invalid Request: expected a JSON object")
        }
        let id = msg["id"]
        guard let method = msg["method"]?.string else {
            // A response to something we sent (we never send requests) → ignore.
            if id != nil, msg["result"] != nil || msg["error"] != nil { return nil }
            return Self.errorResponse(id: id ?? .null, code: -32600, message: "Invalid Request: missing \"method\"")
        }
        let params = msg["params"] ?? .object([:])

        guard let id else {
            handleNotification(method, params)
            return nil
        }
        if msg["jsonrpc"]?.string != "2.0" {
            log("warning: request without jsonrpc \"2.0\" (method \(method))")
        }

        switch method {
        case "initialize":
            return Self.result(id: id, initialize(params))
        case "ping":
            return Self.result(id: id, .object([:]))
        case "tools/list":
            return Self.result(id: id, ["tools": .array(MCPTools.all.map { $0.definition })])
        case "tools/call":
            guard let name = params["name"]?.string else {
                return Self.errorResponse(id: id, code: -32602, message: "Invalid params: tools/call needs \"name\"")
            }
            guard let tool = MCPTools.all.first(where: { $0.name == name }) else {
                return Self.errorResponse(id: id, code: -32602, message: "Unknown tool: \(name). Available: \(MCPTools.all.map(\.name).joined(separator: ", "))")
            }
            let args = params["arguments"]?.object ?? [:]
            if let a = params["arguments"], !a.isNull, a.object == nil {
                return Self.errorResponse(id: id, code: -32602, message: "Invalid params: \"arguments\" must be an object")
            }
            let ctx = ToolContext(server: self, progressToken: params["_meta"]?["progressToken"])
            let output = await MCPTools.invoke(tool, ToolArgs(args), ctx)
            if Task.isCancelled { return nil }
            return Self.result(id: id, output.json)
        default:
            return Self.errorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private func handleNotification(_ method: String, _ params: JSON) {
        switch method {
        case "notifications/initialized":
            log("client \(clientName) initialized")
        case "notifications/cancelled":
            if let rid = params["requestId"] {
                log("client cancelled request \(rid.serialized())\(params["reason"]?.text.map { ": \($0)" } ?? "")")
                inFlight.cancel(key: rid.serialized())
            }
        default:
            break  // unknown notifications are ignored per JSON-RPC
        }
    }

    private func initialize(_ params: JSON) -> JSON {
        let requested = params["protocolVersion"]?.string ?? Self.latestProtocol
        let version = Self.supportedProtocols.contains(requested) ? requested : Self.latestProtocol
        if let info = params["clientInfo"] {
            clientName = [info["name"]?.string, info["version"]?.string].compactMap { $0 }.joined(separator: " ")
        }
        log("initialize from \(clientName) (asked \(requested), using \(version))")
        return [
            "protocolVersion": .string(version),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "masterdl", "title": "Master Downloader", "version": .string(CLIInfo.version)],
            "instructions": .string(MCPTools.instructions),
        ]
    }

    // MARK: API access (config re-read so an app restart with a new port/token just works)

    func api() throws -> LocalAPI {
        let config = try APIConfig.load()
        apiLock.lock()
        defer { apiLock.unlock() }
        if let c = cachedAPI, c.config.base == config.base, c.config.token == config.token { return c }
        let a = LocalAPI(config: config, source: "mcp")
        cachedAPI = a
        return a
    }

    // MARK: Output

    func notify(_ method: String, _ params: JSON) {
        writer.send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    func log(_ s: String) {
        FileHandle.standardError.write(Data("[masterdl-mcp] \(s)\n".utf8))
    }

    static func result(id: JSON, _ result: JSON) -> JSON {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func errorResponse(id: JSON, code: Int, message: String) -> JSON {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }
}

/// Serialises writes to stdout: one JSON message per line.
final class MessageWriter: @unchecked Sendable {
    private let lock = NSLock()

    func send(_ message: JSON) {
        let line = message.serialized() + "\n"
        lock.lock()
        defer { lock.unlock() }
        FileHandle.standardOutput.write(Data(line.utf8))
    }
}

/// Tracks running request tasks so they can be cancelled and awaited at EOF.
final class InFlight: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var byRequest: [String: UUID] = [:]

    func start(key: String?, _ operation: @escaping @Sendable () async -> Void) {
        let token = UUID()
        lock.lock()
        defer { lock.unlock() }
        let task = Task {
            await operation()
            self.finish(token, key)
        }
        tasks[token] = task
        if let key { byRequest[key] = token }
    }

    private func finish(_ token: UUID, _ key: String?) {
        lock.lock()
        defer { lock.unlock() }
        tasks[token] = nil
        if let key, byRequest[key] == token { byRequest[key] = nil }
    }

    func cancel(key: String) {
        lock.lock()
        let task = byRequest[key].flatMap { tasks[$0] }
        lock.unlock()
        task?.cancel()
    }

    func waitForAll() async {
        while true {
            let pending = lock.withLock { Array(tasks.values) }
            if pending.isEmpty { return }
            for t in pending { await t.value }
        }
    }
}
