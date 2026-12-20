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

#if canImport(AudioToolbox)
private final class LoadedIsolator: @unchecked Sendable {
  private let lock = NSLock()
  private var isolator: VoiceIsolator?
  func set(_ value: VoiceIsolator?) { lock.withLock { isolator = value } }
  func get() -> VoiceIsolator? { lock.withLock { isolator } }
}

// One unit is created at a time. Tests run in parallel, and a hosted CI runner that creates
// the first unit promptly did not finish three at once within the deadline.
private let isolatorLoading = DispatchQueue(label: "VoiceIsolationTests.load")

/// Loads the unit with a deadline, so a host whose audio stack stalls skips instead of hanging.
/// The deadline covers the wait for a load that is already running.
private func loadIsolator() -> VoiceIsolator? {
  let loaded = LoadedIsolator()
  let done = DispatchSemaphore(value: 0)
  isolatorLoading.async {
    loaded.set(VoiceIsolator())
    done.signal()
  }
  guard done.wait(timeout: .now() + 10) == .success else { return nil }
  return loaded.get()
}

// The unit exists on macOS 13 and iOS 16. Hosts without it skip these instead of failing.
// A host can also create one unit and then stall on the next, which no trait can know in
// advance, so each test below also returns early when a unit does not load in time.
private let isolatorAvailable = loadIsolator() != nil

/// Deterministic white noise with mains hum, about 0.036 RMS: steady sound that is not a voice.
private func steadyNoise(seconds: Int) -> Data {
  var state: UInt64 = 0x9E37_79B9_7F4A_7C15
  var pcm = Data(capacity: seconds * 32_000)
  for index in 0..<(seconds * 16_000) {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    let white = (Float(state >> 40) / Float(1 << 24) * 2 - 1) * 0.05
    let hum = 0.03 * sin(2 * Float.pi * 100 * Float(index) / 16_000)
    let sample = Int16((white + hum) * 32_767).littleEndian
    withUnsafeBytes(of: sample) { pcm.append(contentsOf: $0) }
  }
  return pcm
}

private func split(_ pcm: Data, frameBytes: Int) -> [Data] {
  stride(from: 0, to: pcm.count, by: frameBytes).map { offset in
    Data(pcm.dropFirst(offset).prefix(frameBytes))
  }
}

private func isolate(_ pcm: Data, frameBytes: Int, with isolator: VoiceIsolator) -> Data {
  var output = Data(capacity: pcm.count)
  for frame in split(pcm, frameBytes: frameBytes) { output.append(isolator.process(frame)) }
  output.append(isolator.drain())
  return output
}

@Test(.enabled(if: isolatorAvailable))
func voiceIsolatorPutsSteadyNoiseBelowTheQuietFrameCutoff() throws {
  guard let isolator = loadIsolator() else { return }
  let raw = steadyNoise(seconds: 4)
  // Unprocessed, this noise is loud enough that every frame would be uploaded.
  #expect(MicrophoneHistory.rms(raw) > 0.02)
  #expect(PauseFilter.trim(raw).count == raw.count)

  let isolated = isolate(raw, frameBytes: 640, with: isolator)
  // Isolation delays the voice inside the unit, but a take keeps its length and timing.
  #expect(isolated.count == raw.count)
  let settled = Data(isolated.suffix(3 * 32_000))
  #expect(MicrophoneHistory.rms(settled) < 0.002)
  #expect(PauseFilter.trim(settled).isEmpty)
}

@Test(.enabled(if: isolatorAvailable))
func voiceIsolatorKeepsEverySampleForAnyFrameSize() throws {
  let raw = steadyNoise(seconds: 1)
  // 20 ms AudioQueue buffers, a resampled engine tap, a frame above the unit's slice limit
  // and one far below it.
  for frameBytes in [640, 1_366, 6_000, 100] {
    guard let isolator = loadIsolator() else { return }
    #expect(isolate(raw, frameBytes: frameBytes, with: isolator).count == raw.count)
  }

  guard let isolator = loadIsolator() else { return }
  #expect(isolator.drain().isEmpty)
  // Incomplete samples are never guessed at, and a finished take passes later frames through.
  let odd = Data([1, 2, 3])
  #expect(isolator.process(odd) == odd)
  let frame = Data(raw.prefix(640))
  #expect(isolator.process(frame) == frame)
  #expect(isolator.drain().isEmpty)
}

@Test func captureDoesNotWaitForTheIsolatorAndLosesNothingIfItNeverLoads() {
  let raw = steadyNoise(seconds: 1)
  let pipe = VoiceIsolationPipe(patienceBytes: 16_000)
  var output = Data()
  var held = 0
  for frame in split(raw, frameBytes: 640) {
    let released = pipe.process(frame)
    if released.isEmpty { held += 1 }
    output.append(released)
  }
  // Half a second of frames waited. Then everything left unprocessed, in order.
  #expect(held == 25)
  output.append(pipe.finish())
  #expect(output == raw)
}

@Test func takeThatEndsWhileTheIsolatorLoadsIsKeptUnprocessed() {
  let frame = Data(steadyNoise(seconds: 1).prefix(640))
  let pipe = VoiceIsolationPipe()
  #expect(pipe.process(frame).isEmpty)
  #expect(pipe.finish() == frame)
  // Whatever arrives after the take ended passes through untouched.
  pipe.resolve(nil)
  #expect(pipe.process(frame) == frame)
  #expect(pipe.finish().isEmpty)

  let unavailable = VoiceIsolationPipe()
  unavailable.resolve(nil)
  #expect(unavailable.process(frame) == frame)
}

@Test(.enabled(if: isolatorAvailable))
func framesCapturedWhileTheIsolatorLoadsAreIsolatedToo() throws {
  let raw = steadyNoise(seconds: 4)
  guard let isolator = loadIsolator() else { return }
  let pipe = VoiceIsolationPipe()
  var output = Data()
  for (index, frame) in split(raw, frameBytes: 640).enumerated() {
    if index == 10 { pipe.resolve(isolator) }
    output.append(pipe.process(frame))
  }
  output.append(pipe.finish())
  #expect(output.count == raw.count)
  #expect(MicrophoneHistory.rms(Data(output.suffix(3 * 32_000))) < 0.002)
}

@Test func releasedAudioIsDeliveredInFramesTheQuietFrameFilterCanJudge() {
  let raw = steadyNoise(seconds: 1)
  let frames = VoiceIsolationPipe.frames(Data(raw.prefix(1_500)), limit: 640)
  #expect(frames.map(\.pcm.count) == [640, 640, 220])
  #expect(frames.reduce(Data()) { $0 + $1.pcm } == Data(raw.prefix(1_500)))
  #expect(frames[0].level == MicrophoneHistory.rms(Data(raw.prefix(640))))
  #expect(VoiceIsolationPipe.frames(Data(), limit: 640).isEmpty)
}

@Test(.enabled(if: isolatorAvailable))
func resetReusesOneIsolatorForTwoConsecutiveTakes() throws {
  guard let isolator = loadIsolator() else { return }
  let raw = steadyNoise(seconds: 4)
  #expect(isolator.isHealthy)

  let first = isolate(raw, frameBytes: 640, with: isolator)
  #expect(first.count == raw.count)
  #expect(MicrophoneHistory.rms(Data(first.suffix(3 * 32_000))) < 0.002)

  // The same unit serves the next take: reset returns it to the start of a take.
  #expect(isolator.reset())
  #expect(isolator.isHealthy)
  let second = isolate(raw, frameBytes: 640, with: isolator)
  #expect(second.count == raw.count)
  #expect(MicrophoneHistory.rms(Data(second.suffix(3 * 32_000))) < 0.002)
}

@Test(.enabled(if: isolatorAvailable))
func poolHandsOutWarmIsolatorsAndDropsTheRest() throws {
  let pool = VoiceIsolatorPool(idleTimeout: .seconds(60))
  #expect(pool.acquire() == nil)

  guard let first = loadIsolator() else { return }
  pool.release(first)
  #expect(pool.acquire() != nil)
  // One slot only: taking the unit empties the pool again.
  #expect(pool.acquire() == nil)

  guard let second = loadIsolator() else { return }
  pool.release(second)
  pool.clear()
  #expect(pool.acquire() == nil)
}

@Test(.enabled(if: isolatorAvailable))
func poolDropsUnitsThatSatIdlePastTheTimeout() throws {
  let pool = VoiceIsolatorPool(idleTimeout: .milliseconds(40))
  guard let isolator = loadIsolator() else { return }
  pool.release(isolator)
  #expect(pool.acquire() != nil)

  guard let again = loadIsolator() else { return }
  pool.release(again)
  Thread.sleep(forTimeInterval: 0.15)
  #expect(pool.acquire() == nil)
}

@Test(.enabled(if: isolatorAvailable))
func pipeFromWarmPoolIsolatesTheVeryFirstFrame() throws {
  let pool = VoiceIsolatorPool()
  guard let warm = loadIsolator() else { return }
  pool.release(warm)
  let pipe = VoiceIsolationPipe.loading(pool: pool)
  // The warm unit left the pool for the pipe: no cold load, no backlog wait.
  #expect(pool.acquire() == nil)

  let raw = steadyNoise(seconds: 4)
  // A whole take in one call. A cold pipe would pass it through unprocessed while the unit
  // loads; this pipe is already isolating, so the audio comes back isolated at once.
  let released = pipe.process(raw)
  #expect(!released.isEmpty)
  var output = released
  output.append(pipe.finish())
  #expect(output.count == raw.count)
  #expect(MicrophoneHistory.rms(Data(raw.suffix(3 * 32_000))) > 0.02)
  #expect(MicrophoneHistory.rms(Data(output.suffix(3 * 32_000))) < 0.002)
}
#endif
