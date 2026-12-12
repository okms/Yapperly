import Foundation

/// A local stdio MCP tool. Callers supply all text and cannot run commands or read history.
public struct WritingAgent {
  let style: StudioStyle
  public init(style: StudioStyle) { self.style = style }

  public func reply(_ line: String) -> String? {
    typealias Object = [String: Any]
    var id: Any = NSNull()
    func reply(_ payload: Object, error: Bool = false) -> String {
      let message: Object = ["jsonrpc": "2.0", "id": id, error ? "error" : "result": payload]
      guard let data = try? JSONSerialization.data(withJSONObject: message) else { return "" }
      return String(decoding: data, as: UTF8.self)
    }
    func failure(_ code: Int, _ message: String) -> String {
      reply(["code": code, "message": message], error: true)
    }
    guard line.utf8.count <= 524288, let json = try? JSONSerialization.jsonObject(with: Data(line.utf8))
    else { return failure(-32700, "Invalid JSON or oversized request") }
    guard let request = json as? Object, request["jsonrpc"] as? String == "2.0",
      let method = request["method"] as? String else { return failure(-32600, "Invalid request") }
    guard let token = request["id"] else { return nil }
    guard token is String || token is NSNumber else { return failure(-32600, "Invalid identifier") }
    id = token
    let params = request["params"] as? Object
    switch method {
    case "initialize":
      return reply(["protocolVersion":"2025-06-18", "capabilities":["tools":Object()],
                    "serverInfo":["name":"yapperly","version":"0.4.0"]])
    case "ping": return reply([:])
    case "tools/list":
      let schema: Object = ["type":"object","properties":["text":["type":"string"]],
                            "required":["text"], "additionalProperties":false]
      return reply(["tools":[["name":"apply_replacements",
        "description":"Apply Yapperly’s local spelling rules to supplied text.", "inputSchema":schema] as Object]])
    case "tools/call":
      guard params?["name"] as? String == "apply_replacements",
        let args = params?["arguments"] as? Object, args.count == 1,
        let text = args["text"] as? String, text.utf8.count <= 65536
      else { return failure(-32602, "Expected apply_replacements and at most 64 KiB of text") }
      do {
        let result = try WritingRules(style.rules).apply(text)
        return reply(["content":[["type":"text", "text":result]]])
      } catch { return failure(-32603, "Check your replacement rules") }
    default: return failure(-32601, "Unknown method")
    }
  }
}
