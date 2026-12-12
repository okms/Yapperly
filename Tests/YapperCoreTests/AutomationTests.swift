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
