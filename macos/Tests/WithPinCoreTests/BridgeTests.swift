import Darwin
import Foundation
import XCTest
import WithPinCore

final class BridgeTests: XCTestCase {
    @MainActor
    func testMCPDiscoveryAndRetryOverUnixSocket() async throws {
        let directory = URL(fileURLWithPath: "/private/tmp/wp-test-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try PinStore(url: directory.appendingPathComponent("items.sqlite"))
        let socketPath = directory.appendingPathComponent("mcp.sock")
        let listener = try PinMCP(socket: socketPath, create: { input in
            let saved = try store.create(input.draft(), requestID: input.requestID)
            return (saved.task.id, saved.task.reminderState)
        }, onFailure: { XCTFail($0) })
        defer { listener.stop() }
        let result = try await Task.detached {
            let request = UUID().uuidString
            try Self.discardReceipt(to: socketPath, request: request, title: "整理反馈")
            let client = try SocketClient(socketPath)
            defer { client.close() }
            try client.initialize()
            let tools = try client.call(id: 2, method: "tools/list")
            let names = (tools["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            XCTAssertEqual(names, ["create_task"])
            let receipt = try client.call(id: 3, method: "tools/call", params: Self.arguments(request, title: "整理反馈"))
            let changed = try client.call(id: 4, method: "tools/call", params: Self.arguments(request, title: "这是另一个任务"))
            return ((receipt["structuredContent"] as? [String: String]) ?? [:], changed["isError"] as? Bool)
        }.value
        let tasks = try store.tasks()
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks.first?.draft.source?.ref, "withtype://history/1770000000000-ab12c")
        XCTAssertEqual(tasks.first?.draft.source?.excerpt, "请整理反馈")
        XCTAssertEqual(tasks.first?.draft.due, ISO8601DateFormatter().date(from: "2026-11-23T17:00:00+08:00"))
        XCTAssertNil(tasks.first?.draft.remind)
        XCTAssertEqual(result.0["task_id"], tasks.first?.id.uuidString.lowercased())
        XCTAssertEqual(result.0["reminder_status"], "not_requested")
        XCTAssertEqual(result.1, true)
    }

    private static func arguments(_ request: String, title: String) -> [String: Any] {
        ["name": "create_task", "arguments": [
            "request_id": request, "title": title, "due_at": "2026-11-23T17:00:00+08:00",
            "source": ["app": "WithType", "ref": "withtype://history/1770000000000-ab12c", "excerpt": "请整理反馈"]
        ]]
    }

    private static func discardReceipt(to path: URL, request: String, title: String) throws {
        let client = try SocketClient(path)
        defer { client.close() }
        try client.initialize()
        try client.send(id: 2, method: "tools/call", params: arguments(request, title: title))
        // Simulate the caller discarding the receipt after the server commits.
        _ = try client.readResponse(id: 2)
    }
}

private final class SocketClient {
    let fd: Int32

    init(_ path: URL) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.path.utf8CString.map { UInt8(bitPattern: $0) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        var connected = false
        for _ in 0..<50 {
            if withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }) == 0 {
                connected = true
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        if !connected {
            let failure = POSIXErrorCode(rawValue: errno) ?? .EIO
            close()
            throw POSIXError(failure)
        }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    func close() { Darwin.close(fd) }

    func initialize() throws {
        let initialized = try call(id: 1, method: "initialize", params: ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "WithType", "version": "test"]])
        XCTAssertEqual(initialized["protocolVersion"] as? String, "2025-11-25")
        try send(method: "notifications/initialized")
    }

    func send(id: Int? = nil, method: String, params: [String: Any] = [:]) throws {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if let id { message["id"] = id }
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        guard data.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == data.count else { throw POSIXError(.EIO) }
    }

    func call(id: Int, method: String, params: [String: Any] = [:]) throws -> [String: Any] {
        try send(id: id, method: method, params: params)
        return try readResponse(id: id)
    }

    func readResponse(id: Int) throws -> [String: Any] {
        var response = Data()
        while response.count < 32768 {
            var byte: UInt8 = 0
            guard read(fd, &byte, 1) == 1 else { throw POSIXError(.EIO) }
            if byte == 10 { break }
            response.append(byte)
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
        XCTAssertEqual(json["id"] as? Int, id)
        return try XCTUnwrap(json["result"] as? [String: Any])
    }
}
