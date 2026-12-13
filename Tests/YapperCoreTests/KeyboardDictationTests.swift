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

@Test func keyboardCloudProfileUsesOnlySelectedSpeechSettingsAndNeedsNoAppleModel() throws {
  var settings = Options()
  settings.instruction = "private cleanup instruction"
  settings.polish = true
  settings.base = "https://unused.invalid/v1"
  let profile = try KeyboardProvider(settings, key: "test-key")
  #expect(profile.options.route == .live)
  #expect(profile.options.model == settings.model)
  #expect(!profile.options.polish)
  #expect(profile.options.instruction != settings.instruction)
  #expect(profile.options.base != settings.base)
  #expect(!profile.requiresSpeechAssets)
  #expect(throws: KeyboardNotice.self) { try KeyboardProvider(settings, key: "") }
  settings.route = .apple
  let local = try KeyboardProvider(settings, key: "unused")
  #expect(local.requiresSpeechAssets)
  #expect(local.key.isEmpty)
}

@Test func keyboardSendsLiveAudioAndClosesTransport() async throws {
  let profile = try KeyboardProvider(Options(), key: "test-key")
  let socket = KeyboardSocket()
  let frames = AsyncThrowingStream<Data, Error> { sink in
    sink.yield(Data([1, 2]))
    sink.finish()
  }
  let (updates, sink) = AsyncStream<String>.makeStream()
  let text = try await profile.stream(frames, using: socket) { result in
    sink.yield(result.text + "|" + result.draft)
  }
  sink.finish()
  var received = [String]()
  for await update in updates { received.append(update) }
  #expect(received == ["|Hei", "Hei|the", "Hei|there"])
  #expect(text == "Hei there")
  #expect(await socket.events == ["open", "2", "12800", "finish", "close"])
}

private actor KeyboardSocket: LiveTransport {
  var events = [String]()
  var notify: (@Sendable (Transcript) -> Void)?
  func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void) {
    events.append("open")
    notify = update
  }
  func write(_ pcm: Data) {
    events.append(String(pcm.count))
    guard pcm.count == 2 else { return }
    var transcript = Transcript()
    transcript.accept(.draft("Hei"))
    notify?(transcript)
    transcript.accept(.final("Hei"))
    transcript.accept(.draft("the"))
    notify?(transcript)
    transcript.accept(.draft("there"))
    notify?(transcript)
  }
  func finish() -> String { events.append("finish"); return "Hei there" }
  func close() { events.append("close") }
}

@Test func keyboardBatchPreservesCustomEndpointAndMixedSpeech() async throws {
  var settings = Options()
  settings.route = .compatible
  settings.base = "https://example.invalid/v1"
  settings.model = "test-model"
  let profile = try KeyboardProvider(settings, key: "test-key")
  let text = try await profile.batch(Data([1, 2])) { options, key, pcm in
    #expect(options.base == "https://example.invalid/v1")
    #expect(options.model == "test-model")
    #expect(key == "test-key")
    #expect(pcm == Data([1, 2]))
    return "Jeg switcher back and forth"
  }
  #expect(text == "Jeg switcher back and forth")
}

@Test func keyboardLiveCountsAudioWithoutRetainingASecondRecording() throws {
  var take = KeyboardTake()
  let id = try take.start(document: UUID(), fullAccess: true, hostBusy: false, streaming: true)
  try take.append(Data(repeating: 1, count: 32_000), id: id)
  #expect(take.seconds == 1)
  let retained = try take.finish(id: id)
  #expect(retained.isEmpty)
}

@Test func keyboardPreviewFollowsRevisionsAndStaysOutOfTheDocument() throws {
  var take = KeyboardTake()
  let document = UUID()
  let id = try take.start(document: document, fullAccess: true, hostBusy: false, streaming: true)
  try take.append(Data([1, 2]), id: id)
  var transcript = Transcript()
  transcript.accept(.final("Hei"))
  transcript.accept(.draft(" the"))
  take.preview(transcript, id: id)
  #expect(take.previewText == "Hei the")
  transcript.accept(.draft("there"))
  take.preview(transcript, id: id)
  #expect(take.previewText == "Hei there")
  _ = try take.finish(id: id)
  #expect(take.previewText == "Hei there")
  transcript.accept(.final("Hei there!"))
  take.preview(transcript, id: id)
  #expect(take.previewText == "Hei there!")
  let final = take.complete("Hei there!", id: id, document: document)
  #expect(final == "Hei there!")
  #expect(take.previewText.isEmpty)
  let next = try take.start(document: document, fullAccess: true, hostBusy: false, streaming: true)
  try take.append(Data([1, 2]), id: next)
  take.preview(transcript, id: id)
  #expect(take.previewText.isEmpty)
  transcript.accept(.draft(String(repeating: "a", count: 500) + " nå"))
  take.preview(transcript, id: next)
  #expect(take.previewText.count <= 256)
  #expect(take.previewText.hasSuffix(" nå"))
  take.cancel()
  #expect(take.previewText.isEmpty)
  let batch = try take.start(document: document, fullAccess: true, hostBusy: false)
  try take.append(Data([1, 2]), id: batch)
  take.preview(transcript, id: batch)
  #expect(take.previewText.isEmpty)
}

@Test func keyboardOpenAILiveTrimsSilenceAndSkipsTrailingPadding() async throws {
  var settings = Options()
  settings.route = .openAILive
  let profile = try KeyboardProvider(settings, key: "test-key")
  let socket = KeyboardSocket()
  let quiet = Data(repeating: 0, count: 3200)
  let loud = Data(repeating: 10, count: 3200)
  let frames = AsyncThrowingStream<Data, Error> { sink in
    for _ in 0..<8 { sink.yield(quiet) }
    sink.yield(loud)
    for _ in 0..<20 { sink.yield(quiet) }
    sink.finish()
  }
  let text = try await profile.stream(frames, using: socket) { _ in }
  #expect(text == "Hei there")
  let events = await socket.events
  // Leading 200ms (6400) + loud (3200) = 9600, followed by 400ms tail (4 * 3200 = 12800).
  // Remaining 16 quiet frames dropped. OpenAI Live skips extra 12800 trailing padding before commit.
  #expect(events == ["open", "9600", "3200", "3200", "3200", "3200", "finish", "close"])
}

@Test func keyboardCloudRejectsAllSilenceWithoutUploading() async throws {
  var settings = Options()
  settings.route = .openAILive
  let live = try KeyboardProvider(settings, key: "test-key")
  let socket = KeyboardSocket()
  let quiet = Data(repeating: 0, count: 3200)
  let frames = AsyncThrowingStream<Data, Error> { sink in
    for _ in 0..<5 { sink.yield(quiet) }
    sink.finish()
  }
  await #expect(throws: KeyboardNotice.noSpeech) {
    try await live.stream(frames, using: socket) { _ in }
  }
  #expect(await socket.events == ["open", "close"])

  settings.route = .openAIBatch
  let batch = try KeyboardProvider(settings, key: "test-key")
  await #expect(throws: KeyboardNotice.noSpeech) {
    try await batch.batch(Data(repeating: 0, count: 32_000)) { _, _, _ in
      Issue.record("All-silent batch should not contact provider")
      return ""
    }
  }
}

@Test func keyboardBatchTrimsPausesAndUploadsUpToFiveMinutesInOneRequest() async throws {
  var settings = Options()
  settings.route = .openAIBatch
  let profile = try KeyboardProvider(settings, key: "test-key")
  // 120 seconds total: 60s loud + 60s silence -> trims to ~60.4s and uploads in ONE request (not split at 60s).
  let pcm = Data(repeating: 10, count: 60 * 32_000) + Data(repeating: 0, count: 60 * 32_000)
  final class SizeBox: @unchecked Sendable {
    private let lock = NSLock()
    var values = [Int]()
    func append(_ value: Int) {
      lock.lock()
      values.append(value)
      lock.unlock()
    }
  }
  let requestSizes = SizeBox()
  let result = try await profile.batch(pcm) { _, _, segment in
    requestSizes.append(segment.count)
    return "trimmed"
  }
  #expect(result == "trimmed")
  #expect(requestSizes.values.count == 1)
  #expect(requestSizes.values[0] < 61 * 32_000)
}

@Test func keyboardTakeTracksDurationWhileStoringOnlyFilteredSpeech() throws {
  var take = KeyboardTake()
  let id = try take.start(document: UUID(), fullAccess: true, hostBusy: false)
  let quiet = Data(repeating: 0, count: 32_000)
  let loud = Data(repeating: 10, count: 32_000)
  try take.append(quiet, id: id, filtered: Data())
  try take.append(loud, id: id, filtered: loud)
  try take.append(quiet, id: id, filtered: Data())
  #expect(take.seconds == 3)
  let stored = try take.finish(id: id)
  #expect(stored == loud)
}

@Test func keyboardBatchUploadsMultipleSegmentsInOrderAndRespectsTrimSilenceFlag() async throws {
  var settings = Options()
  settings.route = .openAIBatch
  let profile = try KeyboardProvider(settings, key: "test-key")
  // 7 minutes of non-silent audio -> splits into 2 segments at 300s boundary and uploads in parallel.
  let pcm = Data(repeating: 10, count: 420 * 32_000)
  actor Tracker {
    var active = 0
    var maxActive = 0
    func enter() { active += 1; maxActive = max(maxActive, active) }
    func leave() { active -= 1 }
  }
  let tracker = Tracker()
  let result = try await profile.batch(pcm, trimSilence: false) { _, _, segment in
    await tracker.enter()
    try await Task.sleep(for: .milliseconds(25))
    await tracker.leave()
    return "seg-\(segment.count)"
  }
  #expect(await tracker.maxActive >= 2)
  #expect(result.split(separator: " ").count == 2)
  #expect(MicrophoneHistory.rms(Data([0, 16, 0, 240])) > 0.1)
}
