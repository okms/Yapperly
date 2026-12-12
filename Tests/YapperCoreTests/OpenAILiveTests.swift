import Foundation
import Testing

@testable import YapperCore

@Suite struct OpenAILiveTests {
  @Test func createsTranscriptionSessionAndConvertsAudioToTwentyFourKilohertz() async throws {
    let channel = FakeOpenAIChannel([
      #"{"type":"session.created"}"#,
      #"{"type":"session.updated"}"#,
      #"{"type":"conversation.item.input_audio_transcription.delta","delta":"hello"}"#,
      #"{"type":"conversation.item.input_audio_transcription.completed","transcript":"hello world"}"#,
    ])
    let live = OpenAILive(channel: channel)
    var options = Options()
    options.route = .openAILive
    options.liveID = "gpt-live-transcribe"
    options.language = "en-US"
    let updates = TranscriptCapture()
    try await live.open(options) { value in updates.append(value) }
    let first = Data([0, 0, 0xff, 0x7f])
    let second = Data([0, 0, 0, 0x80])
    try await live.write(first)
    try await live.write(second)
    #expect(try await live.finish() == "hello world")
    #expect(updates.values.contains { value in value.draft == "hello" })
    let sent = await channel.sent
    #expect(sent.count == 4)
    let session = try #require(
      try JSONSerialization.jsonObject(with: Data(sent[0].utf8)) as? [String: Any])
    let setup = try #require(session["session"] as? [String: Any])
    #expect(setup["type"] as? String == "transcription")
    let audio = try #require(setup["audio"] as? [String: Any])
    let input = try #require(audio["input"] as? [String: Any])
    let format = try #require(input["format"] as? [String: Any])
    #expect(format["rate"] as? Int == 24000)
    let transcription = try #require(input["transcription"] as? [String: Any])
    #expect(transcription["model"] as? String == "gpt-live-transcribe")
    #expect(transcription["languages"] as? [String] == ["en"])
    #expect(input["turn_detection"] is NSNull)
    let append = try #require(
      try JSONSerialization.jsonObject(with: Data(sent[1].utf8)) as? [String: Any])
    #expect(append["type"] as? String == "input_audio_buffer.append")
    let encoded = try #require(append["audio"] as? String)
    #expect(Data(base64Encoded: encoded)?.count == 4)
    let append2 = try #require(
      try JSONSerialization.jsonObject(with: Data(sent[2].utf8)) as? [String: Any])
    let secondAudio = try #require(append2["audio"] as? String)
    let wholeAudio =
      try #require(Data(base64Encoded: encoded)) + #require(Data(base64Encoded: secondAudio))
    #expect(wholeAudio == OpenAILive.resample16kTo24k(first + second))
    let commit = try #require(
      try JSONSerialization.jsonObject(with: Data(sent[3].utf8)) as? [String: Any])
    #expect(commit["type"] as? String == "input_audio_buffer.commit")
  }
}

private actor FakeOpenAIChannel: OpenAIChannel {
  private var incoming: [String]
  private(set) var sent: [String] = []
  init(_ incoming: [String]) { self.incoming = incoming }
  func send(_ text: String) { sent.append(text) }
  func receive() async throws -> String {
    while incoming.isEmpty { try await Task.sleep(for: .seconds(60)) }
    return incoming.removeFirst()
  }
  func close() {}
}

private final class TranscriptCapture: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [Transcript] = []
  var values: [Transcript] {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
  func append(_ value: Transcript) {
    lock.lock()
    defer { lock.unlock() }
    stored.append(value)
  }
}

@Test func bilingualOpenAILiveSetup() async throws {
  let channel = FakeOpenAIChannel([#"{"type":"session.created"}"#, #"{"type":"session.updated"}"#])
  let live = OpenAILive(channel: channel)
  var options = Options()
  options.route = .openAILive
  try await live.open(options)
  await live.close()
  let sent = await channel.sent
  let frame = try #require(JSONSerialization.jsonObject(with: Data(sent[0].utf8)) as? Wire.Object)
  let session = try #require(frame["session"] as? Wire.Object)
  let audio = try #require(session["audio"] as? Wire.Object)
  let input = try #require(audio["input"] as? Wire.Object)
  let speech = try #require(input["transcription"] as? Wire.Object)
  #expect(speech["languages"] as? [String] == ["no", "en"])
}

private actor DelayedOpenAIChannel: OpenAIChannel {
  private var incoming: [String]
  private let completionMessage: String
  private let delay: Duration
  private var commitArrived = false
  private var commitWaiter: CheckedContinuation<Void, Never>?
  private(set) var deliveredAt: ContinuousClock.Instant?

  init(delay: Duration, transcript: String) {
    self.incoming = [#"{"type":"session.created"}"#, #"{"type":"session.updated"}"#]
    self.delay = delay
    self.completionMessage =
      #"{"type":"conversation.item.input_audio_transcription.completed","transcript":""#
      + transcript + #""}"#
  }

  func send(_ text: String) {
    if text.contains("input_audio_buffer.commit") {
      commitArrived = true
      commitWaiter?.resume()
      commitWaiter = nil
    }
  }

  func receive() async throws -> String {
    if !incoming.isEmpty { return incoming.removeFirst() }
    if deliveredAt == nil {
      if !commitArrived {
        await withCheckedContinuation { commitWaiter = $0 }
      }
      try await Task.sleep(for: delay)
      deliveredAt = .now
      return completionMessage
    }
    try await Task.sleep(for: .seconds(60))
    throw CancellationError()
  }

  func close() {}
}

@Test func openAILiveFinishWakesPromptlyWithoutPolling() async throws {
  let channel = DelayedOpenAIChannel(delay: .milliseconds(15), transcript: "fast wakeup")
  let live = OpenAILive(channel: channel)
  var options = Options()
  options.route = .openAILive
  try await live.open(options)
  let text = try await live.finish()
  let finishedAt = ContinuousClock.now
  let deliveredAt = try #require(await channel.deliveredAt)
  #expect(text == "fast wakeup")
  #expect(finishedAt - deliveredAt < .milliseconds(15))
}
