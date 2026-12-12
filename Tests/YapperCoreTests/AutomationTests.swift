import Foundation
import Testing
@testable import YapperCore

@Test func agentIsLocalAndBounded() throws {
  var settings = StudioStyle()
  settings.rules = "air pods = AirPods"
  settings.vocabulary = "private"
  let agent = WritingAgent(style: settings)
  let call = #"{"jsonrpc":"2.0","id":42,"method":"tools/call","params":{"name":"apply_replacements","arguments":{"text":"air pods"}}}"#
  let response = try #require(agent.reply(call))
  #expect(response.contains("AirPods"))
  #expect(!response.contains("private"))
  #expect(agent.reply(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
  #expect(agent.reply(call.replacingOccurrences(of: "apply_replacements", with: "run_shell"))?.contains("error") == true)
  #expect(agent.reply("bad")?.contains("-32700") == true)
  #expect(agent.reply(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)?.contains("apply_replacements") == true)
}

#if os(macOS) || os(Linux)
@Test func mcpRespondsBeforeClientClosesInput() throws {
  var directory = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
  #if os(macOS)
    directory = Bundle(for: CLITestBundle.self).bundleURL.deletingLastPathComponent()
  #endif
  let process = Process()
  process.executableURL = directory.appendingPathComponent("yapperly")
  process.arguments = ["mcp"]
  let input = Pipe(), output = Pipe()
  process.standardInput = input
  process.standardOutput = output
  try process.run()
  defer {
    try? input.fileHandleForWriting.close()
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
  }
  let request = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n"
  try input.fileHandleForWriting.write(contentsOf: Data(request.utf8))
  var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
  try #require(poll(&descriptor, 1, 3000) == 1)
  let data = output.fileHandleForReading.availableData
  let response = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(response["id"] as? Int == 1)
  #expect(response["result"] != nil)
}
#if os(macOS)
private final class CLITestBundle: NSObject {}
#endif
#endif
