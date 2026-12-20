import Foundation
import YapperCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// A pipe may stay open while its writer waits for our reply. Read once per chunk.
func readChunk(limit: Int = 4096) throws -> Data {
  var bytes = [UInt8](repeating: 0, count: limit)
  while true {
    let count = read(STDIN_FILENO, &bytes, limit)
    if count >= 0 { return Data(bytes.prefix(count)) }
    if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }
}

func settings() -> StudioStyle {
  guard let data = UserDefaults(suiteName: "org.yapperly.Yapperly")?.data(forKey: "studioStyle") else {
    return StudioStyle()
  }
  return (try? JSONDecoder().decode(StudioStyle.self, from: data).validated()) ?? StudioStyle()
}

func historyStore() -> TakeStore {
  #if canImport(Darwin)
    let base = URL.applicationSupportDirectory
  #else
    let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share")
  #endif
  let folder = base
    .appendingPathComponent("org.yapperly.Yapperly")
    .appendingPathComponent("Recordings")
  return TakeStore(folder: folder)
}

func serveMCP(allowHistory: Bool) throws {
  let store = allowHistory ? historyStore() : nil
  var pending = Data()
  var discardingOversizedLine = false
  while true {
    let chunk = try readChunk()
    if chunk.isEmpty { break }
    for byte in chunk {
      if byte == 10 {
        if discardingOversizedLine {
          FileHandle.standardError.write(Data("Ignored MCP input line over 64 KiB.\n".utf8))
        } else if let line = String(data: pending, encoding: .utf8),
                  let response = WritingAgent(
                    style: settings(), takeStore: store, allowHistory: allowHistory
                  ).reply(line) {
          FileHandle.standardOutput.write(Data((response + "\n").utf8))
        }
        pending.removeAll(keepingCapacity: true)
        discardingOversizedLine = false
      } else if !discardingOversizedLine {
        if pending.count == 65536 { discardingOversizedLine = true; pending.removeAll() }
        else { pending.append(byte) }
      }
    }
  }
  if !pending.isEmpty, !discardingOversizedLine,
     let line = String(data: pending, encoding: .utf8),
     let response = WritingAgent(
       style: settings(), takeStore: store, allowHistory: allowHistory
     ).reply(line) {
    FileHandle.standardOutput.write(Data((response + "\n").utf8))
  }
}

func parseHistoryFlags(_ args: [String], allowQuery: Bool) -> (query: String, limit: Int, asJSON: Bool)? {
  var limit = 10
  var asJSON = false
  var queryParts: [String] = []
  var idx = 0
  while idx < args.count {
    let arg = args[idx]
    if arg == "--json" {
      asJSON = true
      idx += 1
    } else if arg == "--limit" {
      guard idx + 1 < args.count, let parsed = Int(args[idx + 1]), parsed > 0 else { return nil }
      limit = min(parsed, 100)
      idx += 2
    } else if arg.hasPrefix("-") {
      return nil
    } else if allowQuery {
      queryParts.append(arg)
      idx += 1
    } else {
      return nil
    }
  }
  return (queryParts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines), limit, asJSON)
}

func printTakes(_ takes: [Take], asJSON: Bool) throws {
  if asJSON {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(takes)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
    return
  }
  if takes.isEmpty {
    print("No saved dictations.")
    return
  }
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime]
  for take in takes {
    var meta = [formatter.string(from: take.date), "\(take.wordCount) words"]
    if let s = take.durationSeconds, s > 0 { meta.append("\(s)s") }
    if let r = take.routeName, !r.isEmpty { meta.append(r) }
    if let p = take.presetName, !p.isEmpty { meta.append(p) }
    print("[\(meta.joined(separator: " · "))]\n\(take.text)\n")
  }
}

func printUsage() {
  print("""
    yapperly apply [--offline]                 Apply local replacements (and offline transforms with --offline) to UTF-8 stdin
    yapperly history [--limit N] [--json]      List saved local dictations
    yapperly search <query> [--limit N] [--json]  Search saved local dictations
    yapperly stats [--json]                    Show local dictation WPM and time-saved statistics
    yapperly record [start|stop|toggle|cancel] Trigger dictation in the Yapperly Mac app via yapperly://
    yapperly mcp [--allow-history]             Serve the local MCP tool on stdio (--allow-history enables read-only history/stats tools)
    """)
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "mcp":
  let flags = Set(arguments.dropFirst())
  guard flags.isSubset(of: ["--allow-history"]) else {
    printUsage()
    exit(2)
  }
  try serveMCP(allowHistory: flags.contains("--allow-history"))

case "apply":
  let flags = Set(arguments.dropFirst())
  guard flags.isSubset(of: ["--offline"]) else {
    printUsage()
    exit(2)
  }
  var input = Data()
  while input.count <= 65536 {
    let chunk = try readChunk(limit: min(4096, 65537 - input.count))
    if chunk.isEmpty { break }
    input.append(chunk)
  }
  guard input.count <= 65536, let text = String(data: input, encoding: .utf8) else {
    FileHandle.standardError.write(Data("Expected up to 64 KiB of UTF-8 text.\n".utf8))
    exit(1)
  }
  let style = settings()
  var output = text
  if flags.contains("--offline") {
    let config = OfflineTransform.Config(spokenFormatting: true, selfCorrections: true)
    output = OfflineTransform.apply(output, config: config)
    if !style.spellingTerms.isEmpty {
      output = FuzzyVocabMatcher(terms: style.spellingTerms).apply(output)
    }
  } else {
    if style.offlineTransformConfig.isActive {
      output = OfflineTransform.apply(output, config: style.offlineTransformConfig)
    }
    if style.fuzzyVocabulary, !style.spellingTerms.isEmpty {
      output = FuzzyVocabMatcher(terms: style.spellingTerms).apply(output)
    }
  }
  output = try WritingRules(style.rules).apply(output)
  FileHandle.standardOutput.write(Data(output.utf8))

case "history":
  guard let parsed = parseHistoryFlags(Array(arguments.dropFirst()), allowQuery: false) else {
    FileHandle.standardError.write(Data("Usage: yapperly history [--limit N] [--json]\n".utf8))
    exit(2)
  }
  let takes = Array(try historyStore().entries().prefix(parsed.limit))
  try printTakes(takes, asJSON: parsed.asJSON)

case "search":
  guard let parsed = parseHistoryFlags(Array(arguments.dropFirst()), allowQuery: true),
        !parsed.query.isEmpty else {
    FileHandle.standardError.write(Data("Usage: yapperly search <query> [--limit N] [--json]\n".utf8))
    exit(2)
  }
  let needle = parsed.query.lowercased()
  let matches = try historyStore().entries().filter { take in
    take.text.lowercased().contains(needle)
      || (take.routeName?.lowercased().contains(needle) ?? false)
      || (take.modelName?.lowercased().contains(needle) ?? false)
      || (take.presetName?.lowercased().contains(needle) ?? false)
  }
  try printTakes(Array(matches.prefix(parsed.limit)), asJSON: parsed.asJSON)

case "stats":
  let flags = Set(arguments.dropFirst())
  guard flags.isSubset(of: ["--json"]) else {
    FileHandle.standardError.write(Data("Usage: yapperly stats [--json]\n".utf8))
    exit(2)
  }
  let stats = DictationStats.compute(from: try historyStore().entries())
  if flags.contains("--json") {
    let payload: [String: Any] = [
      "totalTakes": stats.totalTakes,
      "totalWords": stats.totalWords,
      "totalSpeakingSeconds": stats.totalSpeakingSeconds,
      "averageWPM": stats.averageWPM ?? NSNull(),
      "estimatedMinutesSaved": stats.estimatedMinutesSaved,
      "currentStreakDays": stats.currentStreakDays,
      "summaryLine": stats.summaryLine,
    ]
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
  } else {
    print(stats.summaryLine)
  }

case "record":
  #if os(macOS)
    let rest = Array(arguments.dropFirst())
    guard rest.count <= 1 else {
      FileHandle.standardError.write(Data("Usage: yapperly record [start|stop|toggle|cancel]\n".utf8))
      exit(2)
    }
    let action = rest.first?.lowercased() ?? "toggle"
    let allowed: Set<String> = ["start", "stop", "toggle", "cancel"]
    guard allowed.contains(action), let url = URL(string: "yapperly://record/\(action)"),
          MacDeepLink(url: url) != nil else {
      FileHandle.standardError.write(Data("Usage: yapperly record [start|stop|toggle|cancel]\n".utf8))
      exit(2)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = [url.absoluteString]
    try process.run()
    process.waitUntilExit()
    exit(process.terminationStatus)
  #else
    FileHandle.standardError.write(Data("yapperly record is only supported on macOS.\n".utf8))
    exit(1)
  #endif

default:
  printUsage()
}
