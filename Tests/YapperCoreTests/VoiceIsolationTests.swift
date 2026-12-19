import Foundation
import Testing
import YapperCore

@Test func voiceIsolationDefaultsToOnAndKeepsOlderSettingsDecodable() throws {
  let defaults = Options()
  #expect(defaults.voiceIsolation)
  // The default writes nothing, so settings saved before the option existed are byte-compatible.
  let raw = try JSONEncoder().encode(defaults)
  #expect(!String(decoding: raw, as: UTF8.self).contains("isolatesVoice"))

  var older = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
  older["polish"] = true
  let upgraded = try JSONDecoder().decode(
    Options.self, from: JSONSerialization.data(withJSONObject: older))
  #expect(upgraded.voiceIsolation)
  #expect(upgraded.polish)

  var off = Options()
  off.voiceIsolation = false
  #expect(off != defaults)
  let saved = try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(off))
  #expect(!saved.voiceIsolation)
  #expect(saved == off)
  #expect(try !saved.forStorage().voiceIsolation)

  off.voiceIsolation = true
  #expect(off == defaults)
}

@Test func voiceIsolationChangesNoDestination() throws {
  var on = Options()
  var off = Options()
  off.voiceIsolation = false
  for route in Route.allCases {
    on.route = route
    off.route = route
    #expect(on.model == off.model)
    #expect(try on.account == off.account)
    #expect(on.disclosure == off.disclosure)
    #expect(on.connectionChecks == off.connectionChecks)
  }
}

@Test func keyboardPayloadCarriesVoiceIsolation() throws {
  var settings = Options()
  let on = try KeyboardProvider(settings, key: "test-key")
  #expect(on.options.voiceIsolation)

  settings.voiceIsolation = false
  let off = try KeyboardProvider(settings, key: "test-key")
  #expect(!off.options.voiceIsolation)
  #expect(on != off)
  let published = try JSONDecoder().decode(
    [KeyboardProvider].self, from: JSONEncoder().encode([off]))
  #expect(published == [off])
  #expect(published[0].options.voiceIsolation == false)

  // A payload published before the option existed has no such key and means on.
  let legacy = try JSONEncoder().encode([on])
  #expect(!String(decoding: legacy, as: UTF8.self).contains("isolatesVoice"))
  #expect(try JSONDecoder().decode([KeyboardProvider].self, from: legacy)[0].options.voiceIsolation)

  // Every keyboard choice follows the one setting, including optional shortcuts.
  settings.setKeyboardShortcut(.compatible, enabled: true)
  let profiles = try settings.keyboardProfiles { _ in "test-key" }
  #expect(profiles.count > 1)
  #expect(profiles.allSatisfy { !$0.options.voiceIsolation })
}

#if canImport(JavaScriptCore)
import JavaScriptCore

/// Runs the keyboard capture page against a stubbed browser and returns the audio constraints
/// it passed to getUserMedia, as JSON.
private func keyboardCaptureConstraints(_ setup: String) throws -> String {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let source = try String(
    contentsOf: root.appending(path: "Keyboard/VoiceCapture.swift"), encoding: .utf8)
  let script = try #require(source.components(separatedBy: "<script>").last?
    .components(separatedBy: "</script>").first)
  let js = try #require(JSContext())
  js.evaluateScript("""
    let requested = null;
    const trackStub = {muted:false, stop(){}};
    const stream = {getTracks:()=>[trackStub],getAudioTracks:()=>[trackStub]};
    const node = {connect(){},disconnect(){}};
    const window = {webkit:{messageHandlers:{pcm:{postMessage(){}}}},addEventListener(){}};
    const navigator = {mediaDevices:{getUserMedia:async constraints=>{requested=constraints;return stream}}};
    class AudioContext {
      get sampleRate(){return 16000}
      resume(){} close(){} createMediaStreamSource(){return {connect(){}}} createScriptProcessor(){return node}
    }
    function btoa(){return "encoded"}
    """)
  js.evaluateScript(setup)
  js.evaluateScript(script)
  #expect(js.exception == nil)
  return try #require(js.evaluateScript("JSON.stringify(requested && requested.audio)")?.toString())
}

@Test func keyboardCaptureAsksWebKitForVoiceProcessingOnlyWhenIsolating() throws {
  let isolated = try #require(
    JSONSerialization.jsonObject(
      with: Data(try keyboardCaptureConstraints("window.voiceIsolation = true").utf8))
      as? [String: Any])
  #expect(isolated["channelCount"] as? Int == 1)
  #expect(isolated["echoCancellation"] as? Bool == true)
  #expect(isolated["noiseSuppression"] as? Bool == true)

  // Off, and a page that was never told, keep the unprocessed capture used before the option.
  for setup in ["window.voiceIsolation = false", ""] {
    let plain = try #require(
      JSONSerialization.jsonObject(with: Data(try keyboardCaptureConstraints(setup).utf8))
        as? [String: Any])
    #expect(plain["channelCount"] as? Int == 1)
    #expect(plain["echoCancellation"] as? Bool == false)
    #expect(plain["noiseSuppression"] as? Bool == false)
  }
}
#endif
