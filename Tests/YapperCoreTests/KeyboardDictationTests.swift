import Foundation
import Testing
import YapperCore
@Test func keyboardReservesOnlyMissingSpeechAssets() async throws {
  var checks = 0
  var reservations = 0
  try await KeyboardSpeechAssets.ensureReady(check: {
    checks += 1
    if checks == 1 { throw KeyboardNotice.missingLanguage }
  }, reserve: { reservations += 1 })
  #expect(checks == 2)
  #expect(reservations == 1)
  try await KeyboardSpeechAssets.ensureReady(check: {}, reserve: { reservations += 1 })
  await #expect(throws: KeyboardNotice.unsupportedLanguage) {
    try await KeyboardSpeechAssets.ensureReady(check: {
      throw KeyboardNotice.unsupportedLanguage
    }, reserve: { reservations += 1 })
  }
  #expect(reservations == 1)
}

@Test func keyboardDocumentOwnershipAndConflicts() throws {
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

  do {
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
}

@Test func keyboardAudioDurationAndStorage() throws {
  var take = KeyboardTake()
  let id = try take.start(document: UUID(), fullAccess: true, hostBusy: false)
  #expect(throws: Problem.self) { try take.finish(id: id) }
  #expect(throws: Problem.self) { try take.append(Data([1]), id: id) }
  try take.append(Data(repeating: 0, count: 91 * 32000), id: id)
  #expect(throws: Problem.self) { try take.append(Data(repeating: 0, count: 600 * 32000), id: id) }
  take.cancel()
  #expect(take.phase == .idle)

  do {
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

@Test func keyboardCloudConfigurationAndBatchRouting() async throws {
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

  do {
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
}

@Test func liveKeyboardTransportStorageAndPreview() async throws {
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

  var take = KeyboardTake()
  let id = try take.start(document: UUID(), fullAccess: true, hostBusy: false, streaming: true)
  try take.append(Data(repeating: 1, count: 32_000), id: id)
  #expect(take.seconds == 1)
  let retained = try take.finish(id: id)
  #expect(retained.isEmpty)

  do {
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

@Test func keyboardCloudSilenceHandling() async throws {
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

  do {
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
}

@Test func keyboardBatchTrimmingAndSegmentation() async throws {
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

  do {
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
}

@Test func keyboardMenuDecodesLegacyJSONWithoutPresetKeys() throws {
  let profiles = try Options().keyboardProfiles { _ in "fixture" }
  let menu = try KeyboardMenu(profiles: profiles)
  #expect(menu.presets.isEmpty)
  #expect(menu.selectedPresetID == nil)
  #expect(menu.selectedPreset == nil)

  // A menu stored before presets existed has neither key.
  var legacyObject = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(menu)) as? [String: Any])
  legacyObject.removeValue(forKey: "presets")
  legacyObject.removeValue(forKey: "selectedPresetID")
  let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)
  let legacy = try JSONDecoder().decode(KeyboardMenu.self, from: legacyData)
  #expect(legacy.publication == menu.publication)
  #expect(legacy.choices == menu.choices)
  #expect(legacy.revision == menu.revision)
  #expect(legacy.route == menu.route)
  #expect(legacy.translation == nil)
  #expect(!legacy.cleans)
  #expect(legacy.presets.isEmpty)
  #expect(legacy.selectedPresetID == nil)

  // Presets and the selection survive a round trip, and an unknown selection is dropped.
  let verbatim = KeyboardPresetChoice(id: UUID(), name: "Verbatim", skipsCleanup: true)
  let formal = KeyboardPresetChoice(id: UUID(), name: "Formal", skipsCleanup: false)
  let withPresets = try KeyboardMenu(
    profiles: profiles, cleans: true, presets: [verbatim, formal], selectedPresetID: formal.id)
  #expect(withPresets.cleans)
  #expect(withPresets.presets == [verbatim, formal])
  #expect(withPresets.selectedPresetID == formal.id)
  #expect(withPresets.selectedPreset == formal)
  let stored = try JSONDecoder().decode(
    KeyboardMenu.self, from: JSONEncoder().encode(withPresets))
  #expect(stored.cleans)
  #expect(stored.presets == [verbatim, formal])
  #expect(stored.selectedPresetID == formal.id)
  let unknown = try KeyboardMenu(profiles: profiles, presets: [verbatim], selectedPresetID: UUID())
  #expect(unknown.selectedPresetID == nil)
  #expect(unknown.selectedPreset == nil)
}

@Test func keyboardMenuSelectsPresetsAndRejectsStaleRevisions() throws {
  let profiles = try Options().keyboardProfiles { _ in "fixture" }
  let preset = KeyboardPresetChoice(id: UUID(), name: "Formal", skipsCleanup: false)
  var menu = try KeyboardMenu(profiles: profiles, presets: [preset])
  #expect(menu.selectedPresetID == nil)
  let revision = menu.revision
  try menu.selectPreset(preset.id, revision: revision)
  #expect(menu.selectedPresetID == preset.id)
  #expect(menu.selectedPreset == preset)
  #expect(menu.revision != revision)
  let rotated = menu.revision

  // Selecting the same preset again changes nothing.
  try menu.selectPreset(preset.id, revision: rotated)
  #expect(menu.revision == rotated)

  // Clearing the selection rotates the revision; clearing again is a no-op.
  try menu.selectPreset(nil, revision: rotated)
  #expect(menu.selectedPresetID == nil)
  #expect(menu.revision != rotated)
  let cleared = menu.revision
  try menu.selectPreset(nil, revision: cleared)
  #expect(menu.revision == cleared)

  // Stale revisions and unknown preset identifiers are rejected.
  #expect(throws: KeyboardNotice.self) { try menu.selectPreset(preset.id, revision: rotated) }
  #expect(throws: KeyboardNotice.self) { try menu.selectPreset(UUID(), revision: menu.revision) }
}

@Test func keyboardCleanerSanitizesSettingsAndValidatesKey() throws {
  var settings = Options()
  settings.route = .openAIBatch
  settings.polish = true
  settings.instruction = "private cleanup instruction"
  settings.writingRules = "Never use em dashes."
  settings.translate = true
  settings.translationTarget = .german
  settings.cursorContext = true
  settings.vocabularyHints = ["term"]
  settings.speechPrompt = "speak slowly"

  #expect(throws: KeyboardNotice.self) { try KeyboardCleaner(settings, key: "") }
  #expect(throws: KeyboardNotice.self) { try KeyboardCleaner(settings, key: " \n ") }

  let cleaner = try KeyboardCleaner(settings, key: " text-key\n")
  #expect(cleaner.key == "text-key")
  #expect(cleaner.options.polish)
  #expect(cleaner.options.instruction == "private cleanup instruction")
  #expect(cleaner.options.writingRules == "Never use em dashes.")
  // Only the text-editor settings travel: never the voice route, translation or capture flags.
  #expect(cleaner.options.route == Options().route)
  #expect(cleaner.options.textModel == Options().textModel)
  #expect(!cleaner.options.translate)
  #expect(cleaner.options.translationTarget == Options().translationTarget)
  #expect(!cleaner.options.cursorContext)
  #expect(cleaner.options.vocabularyHints.isEmpty)
  #expect(cleaner.options.speechPrompt.isEmpty)
  let stored = try JSONEncoder().encode(cleaner)
  #expect(try JSONDecoder().decode(KeyboardCleaner.self, from: stored) == cleaner)

  var compatible = Options()
  compatible.editor = .compatible
  compatible.base = "https://text.example/v1"
  compatible.textModel = "text-model"
  let editor = try KeyboardCleaner(compatible, key: "text-key")
  #expect(editor.options.editor == .compatible)
  #expect(editor.options.base == "https://text.example/v1")
  #expect(editor.options.textModel == "text-model")
}

@Test func keyboardCleanerSharesOnlyWhenPolishIsEnabled() throws {
  var settings = Options()
  #expect(
    settings.keyboardCleaner(style: StudioStyle()) { _ in
      Issue.record("Cleanup is off, so no key may be requested")
      return "text-key"
    } == nil)

  settings.polish = true
  settings.editor = .compatible
  settings.base = "https://text.example/v1"
  let cleaner = try #require(
    settings.keyboardCleaner(style: StudioStyle()) { account in
      #expect(account == "https://text.example/v1")
      return " text-key "
    })
  #expect(cleaner.key == "text-key")
  #expect(cleaner.options.polish)
  #expect(settings.keyboardCleaner(style: StudioStyle()) { _ in throw Problem("locked") } == nil)
  #expect(settings.keyboardCleaner(style: StudioStyle()) { _ in "" } == nil)
}

@Test func keyboardCleanerHonorsPresetPromptsAndSkips() async throws {
  let verbatim = WritingPreset(name: "Verbatim", instruction: "")
  let formal = WritingPreset(name: "Formal", instruction: "Use formal wording.")
  var style = StudioStyle()
  style.presets = [verbatim, formal]
  var settings = Options()
  settings.instruction = "private cleanup instruction"
  let cleaner = try KeyboardCleaner(settings, style: style, key: "text-key")
  #expect(cleaner.presetSkipsCleanup == [verbatim.id])
  #expect(cleaner.presetPrompts == [formal.id: "Use formal wording."])
  #expect(cleaner.skipsCleanup(for: verbatim.id))
  #expect(!cleaner.skipsCleanup(for: formal.id))
  #expect(!cleaner.skipsCleanup(for: nil))
  #expect(!cleaner.skipsCleanup(for: UUID()))

  // A skipping preset returns the text untouched, without any network call.
  #expect(try await cleaner.polish("Hei der", presetID: verbatim.id) == "Hei der")

  // Only presets with a custom prompt override the base instruction.
  #expect(cleaner.options(for: formal.id).instruction == "Use formal wording.")
  #expect(cleaner.options(for: verbatim.id).instruction == "private cleanup instruction")
  #expect(cleaner.options(for: nil).instruction == "private cleanup instruction")
  #expect(cleaner.options(for: UUID()).instruction == "private cleanup instruction")

  // The override reaches the cleanup request body.
  let request = try cleaner.options(for: formal.id).cleanupRequest("Hei")
  let text = String(decoding: try #require(request.httpBody), as: UTF8.self)
  #expect(text.contains("Use formal wording."))
  #expect(!text.contains("private cleanup instruction"))
}

@Test func keyboardUndoRemovesInsertedTextOnly() {
  let document = UUID()
  let undo = KeyboardRevert.undo(document: document, inserted: " Hi there.")
  #expect(undo.isUndo)
  #expect(undo.original.isEmpty)
  #expect(undo.inserted == " Hi there.")
  #expect(undo.deletions(document: document, before: "Note: Hi there.") == 10)
  #expect(undo.deletions(document: UUID(), before: "Note: Hi there.") == nil)
  #expect(undo.deletions(document: document, before: "Note: Hi there. More") == nil)
  #expect(undo.deletions(document: document, before: nil) == nil)
  // An empty insertion can never match, so undoing nothing is safe.
  let empty = KeyboardRevert.undo(document: document, inserted: "")
  #expect(empty.isUndo)
  #expect(empty.deletions(document: document, before: "anything") == nil)
  #expect(empty.deletions(document: document, before: "") == nil)
  // A normal revert that restores something is not an undo.
  let revert = KeyboardRevert(document: document, inserted: " Hi there.", original: " Hei der.")
  #expect(!revert.isUndo)
}

@Test func missingKeyboardDocumentCannotOwnATake() throws {
  var take = KeyboardTake()
  #expect(throws: KeyboardNotice.destination) {
    try take.start(document: nil, fullAccess: true, hostBusy: false)
  }
  #expect(take.phase == .idle)
  #expect(take.id == nil)
  let document = UUID()
  _ = try take.start(document: document, fullAccess: true, hostBusy: false)
  #expect(take.document == document)
}
