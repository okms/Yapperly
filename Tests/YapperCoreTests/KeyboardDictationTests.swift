import Foundation
import Testing
import YapperCore

@Test func keyboardTapStartsWithoutHostAndFinishesOnlyInOriginalDocument() throws {
  let document = UUID()
  var take = KeyboardTake()
  let id = try take.start(document: document, fullAccess: true, hostBusy: false)
  #expect(take.phase == .starting)
  #expect(throws: Problem.self) { try take.start(document: document, fullAccess: true, hostBusy: false) }
  try take.append(Data([1, 2]), id: id)
  #expect(take.phase == .listening)
  let pcm = try take.finish(id: id)
  #expect(pcm == Data([1, 2]))
  #expect(take.phase == .transcribing)
  let result = take.complete("Hello", id: id, document: document)
  #expect(result == "Hello")
  let duplicate = take.complete("Hello", id: id, document: document)
  #expect(duplicate == nil)
  #expect(take.phase == .idle)
}

@Test func keyboardRejectsConflictsMissingAccessAndStaleResults() throws {
  var take = KeyboardTake()
  let doc = UUID()
  #expect(throws: Problem.self) { try take.start(document: doc, fullAccess: false, hostBusy: false) }
  #expect(throws: Problem.self) { try take.start(document: doc, fullAccess: true, hostBusy: true) }
  let old = try take.start(document: doc, fullAccess: true, hostBusy: false)
  take.cancel()
  let id = try take.start(document: doc, fullAccess: true, hostBusy: false)
  try take.append(Data([9, 9]), id: old)
  #expect(take.phase == .starting)
  try take.append(Data([1, 2]), id: id)
  _ = try take.finish(id: id)
  let stale = take.complete("wrong", id: old, document: doc)
  #expect(stale == nil)
  let moved = take.complete("wrong", id: id, document: UUID())
  #expect(moved == nil)
  #expect(take.phase == .idle)
}

@Test func keyboardAudioIsBoundedAndAllowsMoreThanNinetySeconds() throws {
  var take = KeyboardTake()
  let id = try take.start(document: UUID(), fullAccess: true, hostBusy: false)
  #expect(throws: Problem.self) { try take.finish(id: id) }
  #expect(throws: Problem.self) { try take.append(Data([1]), id: id) }
  try take.append(Data(repeating: 0, count: 91 * 32000), id: id)
  #expect(throws: Problem.self) { try take.append(Data(repeating: 0, count: 600 * 32000), id: id) }
  take.cancel()
  #expect(take.phase == .idle)
}

@Test func keyboardRecoversFromStaleExtensionPermissionAfterAppSetup() {
  #expect(KeyboardMicrophone.canRequest(extensionGranted: false, appGranted: true))
  #expect(KeyboardMicrophone.canRequest(extensionGranted: true, appGranted: nil))
  #expect(!KeyboardMicrophone.canRequest(extensionGranted: true, appGranted: false))
  #expect(!KeyboardMicrophone.canRequest(extensionGranted: false, appGranted: false))
}

#if canImport(JavaScriptCore)
import JavaScriptCore

@Test func keyboardWaitsThroughTemporaryMuteButStopsOnTrackEnd() throws {
  let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  let source = try String(contentsOf: root.appending(path: "Keyboard/VoiceCapture.swift"), encoding: .utf8)
  let script = try #require(source.components(separatedBy: "<script>").last?
    .components(separatedBy: "</script>").first)
  let js = try #require(JSContext())
  js.evaluateScript("""
    const events = [], trackStub = {muted:false, stop(){this.stopped=true}};
    const stream = {getTracks:()=>[trackStub],getAudioTracks:()=>[trackStub]};
    const node = {connect(){},disconnect(){}};
    const window = {webkit:{messageHandlers:{pcm:{postMessage:x=>events.push(x)}}},addEventListener(){}};
    const navigator = {mediaDevices:{getUserMedia:async()=>stream}};
    class AudioContext {
      get sampleRate(){return 16000}
      resume(){} close(){} createMediaStreamSource(){return {connect(){}}} createScriptProcessor(){return node}
    }
    function btoa(){return "encoded"}
    function emit(){node.onaudioprocess({inputBuffer:{getChannelData:()=>[0.25]}})}
    """)
  js.evaluateScript(script)
  #expect(js.exception == nil)
  js.evaluateScript("trackStub.muted=true; trackStub.onmute?.(); emit()")
  #expect(js.evaluateScript("events.length")?.toInt32() == 0)
  js.evaluateScript("trackStub.muted=false; trackStub.onunmute?.(); emit()")
  #expect(js.evaluateScript("events.join()")?.toString() == "encoded")
  js.evaluateScript("trackStub.onended(); emit()")
  #expect(js.evaluateScript("trackStub.stopped && events.length === 2")?.toBool() == true)
  #expect(js.exception == nil)
}
#endif

@Test func keyboardNoticeSurvivesRestartWithoutStoringArbitraryText() throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: file) }
  KeyboardNotice.save(.checkingLanguage, to: file)
  #expect(KeyboardNotice.read(file) == .checkingLanguage)
  KeyboardNotice.save(.permission, to: file)
  #expect(KeyboardNotice.read(file) == .permission)
  #expect(try String(contentsOf: file, encoding: .utf8) == "permission")
  try Data("unexpected free text".utf8).write(to: file)
  #expect(KeyboardNotice.read(file) == nil)
  KeyboardNotice.save(.openingMicrophone, to: file)
  KeyboardNotice.save(nil, to: file)
  #expect(!FileManager.default.fileExists(atPath: file.path))
}
