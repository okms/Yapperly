import Foundation
import YapperCore

func settings() throws -> StudioStyle {
  guard let data = UserDefaults(suiteName: "org.yapperly.Yapperly")?.data(forKey: "studioStyle") else {
    return StudioStyle()
  }
  return try JSONDecoder().decode(StudioStyle.self, from: data).validated()
}

switch Array(CommandLine.arguments.dropFirst()) {
case ["mcp"]:
  while let line = readLine() {
    if let response = WritingAgent(style: try settings()).reply(line) {
      FileHandle.standardOutput.write(Data((response + "\n").utf8))
    }
  }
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
