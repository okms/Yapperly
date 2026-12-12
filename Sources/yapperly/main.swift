import Foundation
import YapperCore

func settings() throws -> StudioStyle {
  guard let data = UserDefaults(suiteName: "org.yapperly.Yapperly")?.data(forKey: "studioStyle") else {
    return StudioStyle()
  }
  return (try? JSONDecoder().decode(StudioStyle.self, from: data).validated()) ?? StudioStyle()
}

func serveMCP() throws {
  var pending = Data()
  var discardingOversizedLine = false
  while true {
    let chunk = FileHandle.standardInput.readData(ofLength: 4096)
    if chunk.isEmpty { break }
    for byte in chunk {
      if byte == 10 {
        if discardingOversizedLine {
          FileHandle.standardError.write(Data("Ignored MCP input line over 64 KiB.\n".utf8))
        } else if let line = String(data: pending, encoding: .utf8),
                  let response = WritingAgent(style: try settings()).reply(line) {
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
     let response = WritingAgent(style: try settings()).reply(line) {
    FileHandle.standardOutput.write(Data(response.utf8))
  }
}

switch Array(CommandLine.arguments.dropFirst()) {
case ["mcp"]:
  try serveMCP()
case ["apply"]:
  let input = FileHandle.standardInput.readData(ofLength: 65537)
  guard input.count <= 65536, let text = String(data: input, encoding: .utf8) else {
    FileHandle.standardError.write(Data("Expected up to 64 KiB of UTF-8 text.\n".utf8))
    exit(1)
  }
  let output = try WritingRules(settings().rules).apply(text)
  FileHandle.standardOutput.write(Data(output.utf8))
default:
  print("yapperly apply    Apply local replacements to UTF-8 standard input\nyapperly mcp      Serve the local writing tool on standard input/output")
}
