import Foundation
import Network
import Darwin

// 字段和方法的跨平台契约见 ../../../common/contracts/withtype-bridge.json。
public struct CreateTaskArguments: Decodable {
    public let requestID: UUID
    public let title: String
    public let dueAt: String?
    public let remindAt: String?
    public let source: PinSource?

    enum CodingKeys: String, CodingKey {
        case title, source
        case requestID = "request_id", dueAt = "due_at", remindAt = "remind_at"
    }

    public func draft() throws -> TaskDraft {
        TaskDraft(title: title, due: try date(dueAt), remind: try date(remindAt), source: source)
    }

    private func date(_ input: String?) throws -> Date? {
        guard let input else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: input) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: input) { return date }
        throw PinError.invalid("日期必须包含具体时间和时区。")
    }
}

/// A local MCP transport using newline-delimited JSON-RPC over a private Unix socket.
public final class PinMCP {
    static let protocolVersion = "2025-11-25"
    public typealias Create = @MainActor (CreateTaskArguments) async throws -> (id: UUID, reminder: ReminderState)
    private let listener: NWListener
    private let socket: URL
    private let queue = DispatchQueue(label: "app.andthen.withpin.mcp")
    private let create: Create
    private let disconnected: @MainActor () -> Void
    private var connections = [UUID: NWConnection]()

    public static var defaultSocket: URL {
        URL(fileURLWithPath: "/tmp/withpin-\(getuid())/mcp.sock")
    }

    public init(socket: URL = PinMCP.defaultSocket, create: @escaping Create,
                disconnected: @escaping @MainActor () -> Void = {}, onFailure: @escaping @MainActor (String) -> Void) throws {
        let directory = socket.deletingLastPathComponent()
        if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw PinError.database("无法创建连接目录。") }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw PinError.invalid("WithPin 连接目录权限不正确。")
        }
        // Single desktop instance owns this path. An existing socket may be left by a previous crash.
        if lstat(socket.path, &info) == 0 {
            guard info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFSOCK else {
                throw PinError.invalid("WithPin 连接地址已被占用。")
            }
            let probe = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            if probe >= 0 {
                defer { Darwin.close(probe) }
                var address = sockaddr_un()
                address.sun_family = sa_family_t(AF_UNIX)
                let bytes = Array(socket.path.utf8CString)
                if bytes.count <= MemoryLayout.size(ofValue: address.sun_path) {
                    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
                    let running = withUnsafePointer(to: &address) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
                    }
                    guard !running else { throw PinError.invalid("WithPin 连接已在运行。") }
                }
            }
            try FileManager.default.removeItem(at: socket)
        }
        let parameters = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = .unix(path: socket.path)
        listener = try NWListener(using: parameters)
        self.socket = socket
        self.create = create
        self.disconnected = disconnected
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                Task { @MainActor in onFailure("本机连接启动失败：\(error.localizedDescription)") }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.start(connection) }
        listener.start(queue: queue)
    }

    public func stop() {
        queue.async {
            self.listener.cancel()
            self.connections.values.forEach { $0.cancel() }
            self.connections.removeAll()
            // Network.framework removes its socket path when cancelling the listener.
        }
    }

    private final class Session {
        var buffer = Data()
        var initialized = false
        var ready = false
    }

    private func start(_ connection: NWConnection) {
        guard connections.count < 16 else { connection.cancel(); return }
        let id = UUID()
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .cancelled = state { self?.connections.removeValue(forKey: id) }
            if case .failed = state { self?.connections.removeValue(forKey: id) }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak connection] in connection?.cancel() }
        read(connection, Session())
    }

    private func read(_ connection: NWConnection, _ session: Session) {
        if let newline = session.buffer.firstIndex(of: 10) {
            let message = Data(session.buffer[..<newline])
            session.buffer.removeSubrange(...newline)
            handle(message, session: session) { [weak self] response in
                guard let self else { connection.cancel(); return }
                if let response, var encoded = try? JSONSerialization.data(withJSONObject: response) {
                    encoded.append(10)
                    connection.send(content: encoded, completion: .contentProcessed { error in
                        if error == nil { self.read(connection, session) } else { connection.cancel() }
                    })
                } else {
                    self.read(connection, session)
                }
            }
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, closed, error in
            guard let self, error == nil, !closed, let data, session.buffer.count + data.count <= 32_768 else {
                connection.cancel()
                return
            }
            session.buffer.append(data)
            self.read(connection, session)
        }
    }

    private func handle(_ data: Data, session: Session, reply: @escaping ([String: Any]?) -> Void) {
        guard let rpc = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], rpc["jsonrpc"] as? String == "2.0",
              let method = rpc["method"] as? String else {
            reply(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Invalid request"]]); return
        }
        if method == "notifications/initialized" && rpc["id"] == nil {
            session.ready = session.initialized
            reply(nil)
            return
        }
        guard let id = rpc["id"], id is String || id is NSNumber else { reply(nil); return }
        let params = rpc["params"] as? [String: Any] ?? [:]
        func result(_ value: [String: Any]) { reply(["jsonrpc": "2.0", "id": id, "result": value]) }
        func error(_ code: Int, _ message: String) {
            reply(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
        }
        switch method {
        case "initialize" where !session.initialized:
            session.initialized = true
            result(["protocolVersion": Self.protocolVersion, "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": "WithPin", "version": "0.1.0"]])
        case "ping": result([:])
        case _ where !session.ready: error(-32002, "Initialize WithPin first")
        case "tools/list": result(["tools": [Self.tool]])
        case "withpin/disconnect":
            Task { @MainActor in
                disconnected()
                queue.async { result([:]) }
            }
        case "tools/call":
            guard params["name"] as? String == "create_task", let arguments = params["arguments"] as? [String: Any],
                  let bytes = try? JSONSerialization.data(withJSONObject: arguments),
                  let input = try? JSONDecoder().decode(CreateTaskArguments.self, from: bytes) else {
                error(-32602, "请核对待办字段。"); return
            }
            Task { @MainActor in
                do {
                    let receipt = try await create(input)
                    let status: ReminderState = receipt.reminder == .pending ? .failed : receipt.reminder
                    queue.async {
                        result(["content": [["type": "text", "text": "待办已保存"]],
                                "structuredContent": ["task_id": receipt.id.uuidString.lowercased(), "reminder_status": status.rawValue]])
                    }
                } catch {
                    let message = error.localizedDescription
                    queue.async { result(["isError": true, "content": [["type": "text", "text": message]]]) }
                }
            }
        default: error(-32601, "Method not found")
        }
    }

    private static let tool: [String: Any] = [
        "name": "create_task", "description": "保存一条用户已经确认的待办。",
        "inputSchema": ["type": "object", "required": ["title", "request_id"], "properties": [
            "title": ["type": "string", "minLength": 1, "maxLength": 300],
            "request_id": ["type": "string", "format": "uuid"],
            "due_at": ["type": "string", "format": "date-time"],
            "remind_at": ["type": "string", "format": "date-time"],
            "source": ["type": "object", "required": ["app"], "properties": [
                "app": ["type": "string"], "ref": ["type": "string"], "excerpt": ["type": "string"]
            ]]
        ]]
    ]
}
