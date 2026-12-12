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
    let chunk = try readChunk()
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
    FileHandle.standardOutput.write(Data((response + "\n").utf8))
  }
}

switch Array(CommandLine.arguments.dropFirst()) {
case ["mcp"]:
  try serveMCP()
case ["apply"]:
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
  let output = try WritingRules(settings().rules).apply(text)
  FileHandle.standardOutput.write(Data(output.utf8))
default:
  print("yapperly apply    Apply local replacements to UTF-8 standard input\nyapperly mcp      Serve the local writing tool on standard input/output")
}
