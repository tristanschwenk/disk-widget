import Foundation
import Testing
@testable import DiskWidgetCore

@Suite struct MCPServerTests {
    private func server() -> MCPServer {
        let echo = MCPTool(
            name: "echo", description: "Echo", inputSchema: .object(["type": .string("object")]),
            readOnly: true,
            call: { args in .object(["got": args["x"] ?? .null, "bytes": .number(1024)]) })
        let refuse = MCPTool(
            name: "refuse", description: "Refuse", inputSchema: .object(["type": .string("object")]),
            readOnly: false,
            call: { _ in throw ToolRefusal(message: "locked worktree") })
        return MCPServer(name: "disk-widget", version: "1.2.3", tools: [echo, refuse])
    }

    private func reply(_ s: MCPServer, _ line: String) async throws -> JSONValue {
        let out = try #require(await s.handle(line))
        #expect(!out.contains("\n"))
        return try JSONDecoder().decode(JSONValue.self, from: Data(out.utf8))
    }

    @Test func initializeEchoesKnownVersion() async throws {
        let r = try await reply(server(), #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        #expect(r["id"]?.intValue == 1)
        #expect(r["result"]?["protocolVersion"]?.stringValue == "2025-03-26")
        #expect(r["result"]?["serverInfo"]?["name"]?.stringValue == "disk-widget")
        #expect(r["result"]?["serverInfo"]?["version"]?.stringValue == "1.2.3")
        #expect(r["result"]?["capabilities"]?["tools"] == .object([:]))
    }

    @Test func initializeFallsBackOnUnknownVersion() async throws {
        let r = try await reply(server(), #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        #expect(r["id"]?.stringValue == "a")
        #expect(r["result"]?["protocolVersion"]?.stringValue == "2025-06-18")
    }

    @Test func notificationGetsNoReply() async throws {
        let s = server()
        #expect(await s.handle(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(await s.handle(#"{"jsonrpc":"2.0","method":"whatever/unknown"}"#) == nil)
        #expect(await s.handle("") == nil)
    }

    @Test func toolsListHasAnnotations() async throws {
        let r = try await reply(server(), #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let tools = try #require(r["result"]?["tools"]?.arrayValue)
        #expect(tools.map { $0["name"]?.stringValue } == ["echo", "refuse"])
        #expect(tools[0]["annotations"]?["readOnlyHint"] == .bool(true))
        #expect(tools[0]["annotations"]?["destructiveHint"] == .bool(false))
        #expect(tools[1]["annotations"]?["destructiveHint"] == .bool(true))
        #expect(tools[0]["inputSchema"]?["type"]?.stringValue == "object")
    }

    @Test func toolsCallWrapsResult() async throws {
        let r = try await reply(server(), #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"x":"hi"}}}"#)
        let res = try #require(r["result"])
        #expect(res["isError"] == .bool(false))
        #expect(res["structuredContent"]?["got"]?.stringValue == "hi")
        #expect(res["content"]?.arrayValue?.first?["type"]?.stringValue == "text")
        let text = try #require(res["content"]?.arrayValue?.first?["text"]?.stringValue)
        #expect(text == #"{"bytes":1024,"got":"hi"}"#)
    }

    @Test func toolsCallRefusalIsError() async throws {
        let r = try await reply(server(), #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"refuse"}}"#)
        #expect(r["result"]?["isError"] == .bool(true))
        #expect(r["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue == "locked worktree")
    }

    @Test func unknownToolIsError() async throws {
        let r = try await reply(server(), #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"nope"}}"#)
        #expect(r["result"]?["isError"] == .bool(true))
        #expect(r["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue == "Unknown tool: nope")
    }

    @Test func missingNameIs32602() async throws {
        let r = try await reply(server(), #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{}}"#)
        #expect(r["error"]?["code"]?.intValue == -32602)
        let r2 = try await reply(server(), #"{"jsonrpc":"2.0","id":7,"method":"tools/call"}"#)
        #expect(r2["error"]?["code"]?.intValue == -32602)
    }

    @Test func parseErrorKeepsServing() async throws {
        let s = server()
        let out = try #require(await s.handle("{not json"))
        #expect(out == #"{"error":{"code":-32700,"message":"Parse error"},"id":null,"jsonrpc":"2.0"}"#)
        let r = try await reply(s, #"{"jsonrpc":"2.0","id":8,"method":"ping"}"#)
        #expect(r["result"] == .object([:]))
    }

    @Test func unknownMethodIs32601() async throws {
        let r = try await reply(server(), #"{"jsonrpc":"2.0","id":9,"method":"nope"}"#)
        #expect(r["error"]?["code"]?.intValue == -32601)
    }
}
