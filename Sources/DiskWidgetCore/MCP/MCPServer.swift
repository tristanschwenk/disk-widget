import Foundation

/// A tool error returned to the agent as `isError: true`.
public struct ToolRefusal: Error, Equatable {
    public let message: String
    public init(message: String) { self.message = message }
}

public struct MCPTool: Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue
    public let readOnly: Bool
    public let call: @Sendable (_ arguments: [String: JSONValue]) async throws -> JSONValue

    public init(
        name: String, description: String, inputSchema: JSONValue, readOnly: Bool,
        call: @escaping @Sendable (_ arguments: [String: JSONValue]) async throws -> JSONValue
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.readOnly = readOnly
        self.call = call
    }
}

/// JSON-RPC 2.0 handling for MCP. One request line in, one reply line out.
public actor MCPServer {
    private static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    private let name: String
    private let version: String
    private let tools: [MCPTool]

    public init(name: String, version: String, tools: [MCPTool]) {
        self.name = name
        self.version = version
        self.tools = tools
    }

    /// Returns nil for notifications (no `id`) and for empty lines.
    public func handle(_ line: String) async -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8)),
              case .object = message
        else { return Self.encode(Self.error(id: .null, code: -32700, message: "Parse error")) }

        guard let id = message["id"] else { return nil }
        guard let method = message["method"]?.stringValue else {
            return Self.encode(Self.error(id: id, code: -32600, message: "Invalid Request"))
        }
        let params = message["params"]

        switch method {
        case "initialize":
            let asked = params?["protocolVersion"]?.stringValue
            let chosen = asked.flatMap { Self.supportedVersions.contains($0) ? $0 : nil } ?? Self.supportedVersions[0]
            return Self.encode(Self.result(id: id, .object([
                "protocolVersion": .string(chosen),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string(name), "version": .string(version)]),
            ])))
        case "ping":
            return Self.encode(Self.result(id: id, .object([:])))
        case "tools/list":
            let list = tools.map { t in
                JSONValue.object([
                    "name": .string(t.name),
                    "description": .string(t.description),
                    "inputSchema": t.inputSchema,
                    "annotations": .object([
                        "readOnlyHint": .bool(t.readOnly),
                        "destructiveHint": .bool(!t.readOnly),
                    ]),
                ])
            }
            return Self.encode(Self.result(id: id, .object(["tools": .array(list)])))
        case "tools/call":
            guard case .object = params, let toolName = params?["name"]?.stringValue else {
                return Self.encode(Self.error(id: id, code: -32602, message: "Invalid params"))
            }
            let arguments = params?["arguments"]?.objectValue ?? [:]
            return Self.encode(Self.result(id: id, await callTool(toolName, arguments)))
        default:
            return Self.encode(Self.error(id: id, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func callTool(_ toolName: String, _ arguments: [String: JSONValue]) async -> JSONValue {
        guard let tool = tools.first(where: { $0.name == toolName }) else {
            return Self.toolError("Unknown tool: \(toolName)")
        }
        do {
            let value = try await tool.call(arguments)
            var result: [String: JSONValue] = [
                "content": .array([.object(["type": .string("text"), "text": .string(Self.encode(value))])]),
                "isError": .bool(false),
            ]
            if case .object = value { result["structuredContent"] = value }
            return .object(result)
        } catch let refusal as ToolRefusal {
            return Self.toolError(refusal.message)
        } catch {
            return Self.toolError(error.localizedDescription)
        }
    }

    private static func toolError(_ message: String) -> JSONValue {
        .object([
            "content": .array([.object(["type": .string("text"), "text": .string(message)])]),
            "isError": .bool(true),
        ])
    }

    private static func result(id: JSONValue, _ result: JSONValue) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
    }

    private static func error(id: JSONValue, code: Int, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"), "id": id,
            "error": .object(["code": .number(Double(code)), "message": .string(message)]),
        ])
    }

    private static func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}
