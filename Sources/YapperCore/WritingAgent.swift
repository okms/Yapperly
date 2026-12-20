import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

/// A local stdio MCP tool. Callers supply all text and cannot run commands. History access is
/// strictly opt-in: read-only search and stats appear only when the caller passes a take store
/// and explicitly allows history.
public struct WritingAgent: Sendable {
  let style: StudioStyle
  let takeStore: TakeStore?
  let allowHistory: Bool
  public init(style: StudioStyle, takeStore: TakeStore? = nil, allowHistory: Bool = false) {
    self.style = style
    self.takeStore = takeStore
    self.allowHistory = allowHistory
  }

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
      var tools: [Object] = [["name":"apply_replacements",
        "description":"Apply Yapperly’s local spelling rules to supplied text.", "inputSchema":schema] as Object]
      if allowHistory, takeStore != nil {
        tools.append(["name":"search_history",
          "description":"Search saved dictations by keyword. Read-only: returns text metadata, never audio or file paths.",
          "inputSchema":["type":"object",
            "properties":["query":["type":"string","maxLength":256],
                          "limit":["type":"integer","minimum":1,"maximum":20]],
            "additionalProperties":false] as Object])
        tools.append(["name":"get_stats",
          "description":"Aggregate dictation statistics. Read-only: numeric totals only, never transcript text.",
          "inputSchema":["type":"object","properties":[String: Any](),"additionalProperties":false] as Object])
      }
      return reply(["tools":tools])
    case "tools/call":
      if allowHistory, let store = takeStore, let tool = params?["name"] as? String,
        tool == "search_history" || tool == "get_stats" {
        let args: Object
        if let rawArgs = params?["arguments"] {
          guard let dict = rawArgs as? Object else {
            return failure(-32602, "Expected arguments object for \(tool)")
          }
          args = dict
        } else {
          args = [:]
        }
        guard Set(args.keys).isSubset(of: ["query", "limit"]) else {
          return failure(-32602, "Unexpected arguments for \(tool)")
        }
        switch tool {
        case "search_history":
          let query: String
          switch args["query"] {
          case nil: query = ""
          case let value as String where value.count <= 256: query = value
          default: return failure(-32602, "Expected at most 256 characters for query")
          }
          let limit: Int
          if let rawLimit = args["limit"] {
            #if canImport(CoreFoundation)
              guard let number = rawLimit as? NSNumber,
                CFGetTypeID(number) != CFBooleanGetTypeID(),
                number.doubleValue == Double(number.intValue)
              else { return failure(-32602, "Expected an integer limit") }
              limit = min(max(number.intValue, 1), 20)
            #else
              guard !(rawLimit is Bool), let value = rawLimit as? Int else {
                return failure(-32602, "Expected an integer limit")
              }
              limit = min(max(value, 1), 20)
            #endif
          } else {
            limit = 10
          }
          do {
            let needle = query.lowercased()
            let matches = try store.entries().filter { take in
              needle.isEmpty
                || take.text.lowercased().contains(needle)
                || (take.routeName?.lowercased().contains(needle) ?? false)
                || (take.modelName?.lowercased().contains(needle) ?? false)
                || (take.presetName?.lowercased().contains(needle) ?? false)
            }.prefix(limit)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            let results: [Object] = matches.map { take in
              ["id": take.id.uuidString, "date": formatter.string(from: take.date), "text": take.text,
               "wordCount": take.wordCount, "durationSeconds": take.durationSeconds ?? NSNull() as Any,
               "routeName": take.routeName ?? NSNull() as Any, "modelName": take.modelName ?? NSNull() as Any,
               "presetName": take.presetName ?? NSNull() as Any] as Object
            }
            let data = try JSONSerialization.data(withJSONObject: results)
            return reply(["content":[["type":"text", "text":String(decoding: data, as: UTF8.self)]]])
          } catch { return failure(-32603, "Unable to read saved dictations") }
        default:
          guard args.isEmpty else { return failure(-32602, "get_stats takes no arguments") }
          do {
            let stats = DictationStats.compute(from: try store.entries())
            let payload: Object = ["totalTakes": stats.totalTakes, "totalWords": stats.totalWords,
              "totalSpeakingSeconds": stats.totalSpeakingSeconds,
              "averageWPM": stats.averageWPM ?? NSNull() as Any,
              "estimatedMinutesSaved": stats.estimatedMinutesSaved,
              "currentStreakDays": stats.currentStreakDays, "summaryLine": stats.summaryLine]
            let data = try JSONSerialization.data(withJSONObject: payload)
            return reply(["content":[["type":"text", "text":String(decoding: data, as: UTF8.self)]]])
          } catch { return failure(-32603, "Unable to read saved dictations") }
        }
      }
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
