import Foundation
import Testing

@testable import YapperCore

actor MockSocket: Channel {
  var sent: [String] = []
  var queue: [Event]
  init(_ events: [Event]) { queue = events }
  func send(_ text: String) { sent.append(text) }
  func receive() async throws -> Event {
    if !queue.isEmpty { return queue.removeFirst() }
    try await Task.sleep(for: .seconds(60))
    throw CancellationError()
  }
  func close() {}
}

@Test func streaming() async throws {
  let mock = MockSocket([.ready, .draft("hello"), .final("Hello.")])
  let stream = StreamSession(channel: mock)
  try await stream.open(Options())
  try await stream.write(Data([0, 1]))
  let result = try await stream.finish()
  #expect(result == "Hello.")
  let messages = await mock.sent
  #expect(messages.count == 3)
  #expect(messages.first?.contains("models/gemini-transcribe-live-1") == true)
  #expect(messages[1].contains("audio/pcm;rate=16000"))
  #expect(messages.last?.contains("audioStreamEnd") == true)
}

@Test func turnCompleteEndsStreamImmediately() async throws {
  let mock = MockSocket([.ready, .final("Hello."), .turnComplete])
  let stream = StreamSession(channel: mock)
  try await stream.open(Options())
  try await stream.write(Data([0, 1]))
  let start = ContinuousClock.now
  let result = try await stream.finish()
  let elapsed = ContinuousClock.now - start
  #expect(result == "Hello.")
  #expect(elapsed < .milliseconds(800))
  let messages = await mock.sent
  let audioFrame = try #require(
    JSONSerialization.jsonObject(with: Data(messages[1].utf8)) as? [String: Any])
  let realtimeInput = try #require(audioFrame["realtimeInput"] as? [String: Any])
  let audio = try #require(realtimeInput["audio"] as? [String: Any])
  #expect(audio["mimeType"] as? String == "audio/pcm;rate=16000")
  #expect(audio["data"] as? String == Data([0, 1]).base64EncodedString())
}

@Test func rejectsWrongHandshake() async {
  let stream = StreamSession(channel: MockSocket([.other]))
  await #expect(throws: Problem.self) { try await stream.open(Options()) }
}

@Test func noDraftDelivery() async throws {
  let stream = StreamSession(
    channel: MockSocket([.ready, .draft("partial")]), timeout: .milliseconds(100))
  try await stream.open(Options())
  await #expect(throws: Problem.self) { try await stream.finish() }
}

@Test func noTrafficAfterClose() async throws {
  let mock = MockSocket([.ready])
  let stream = StreamSession(channel: mock, timeout: .milliseconds(5))
  try await stream.open(Options())
  await stream.close()
  await #expect(throws: Problem.self) { try await stream.finish() }
  #expect(await mock.sent.count == 1)
}

@Test func singleUseConnection() async throws {
  let mock = MockSocket([.ready])
  let stream = StreamSession(channel: mock, timeout: .milliseconds(10))
  try await stream.open(Options())
  await #expect(throws: Problem.self) { try await stream.finish() }
  await #expect(throws: Problem.self) { try await stream.write(Data([0, 1])) }
  await stream.close()
  await mock.enqueueReady()
  await #expect(throws: Problem.self) { try await stream.open(Options()) }
  #expect(await mock.sent.count == 2)
}

extension MockSocket {
  func enqueueReady() { queue.append(.ready) }
}

@Test func bilingualGoogleLiveSetupAndAuto() async throws {
  for codes in [["nb-NO", "en-US"], [], ["de-DE"]] {
    var options = Options()
    options.languageChoices = codes
    let mock = MockSocket([.ready])
    let session = StreamSession(channel: mock)
    try await session.open(options)
    await session.close()
    let sent = await mock.sent
    let frame = try #require(JSONSerialization.jsonObject(with: Data(sent[0].utf8)) as? Wire.Object)
    let setup = try #require(frame["setup"] as? Wire.Object)
    let speech = try #require(setup["inputAudioTranscription"] as? Wire.Object)
    #expect(speech["languageCodes"] as? [String] == codes)
  }
}

@Test func geminiLiveReturnsImmediatelyOnTurnComplete() async throws {
  #expect(try Wire.event(Data(#"{"serverContent":{"turnComplete":true}}"#.utf8)) == .turnComplete)
  let mock = MockSocket([.ready, .final("Instant result."), .turnComplete])
  let stream = StreamSession(channel: mock)
  try await stream.open(Options())
  try await stream.write(Data([0, 4]))
  let start = ContinuousClock.now
  let result = try await stream.finish()
  let elapsed = ContinuousClock.now - start
  #expect(result == "Instant result.")
  #expect(elapsed < .milliseconds(800))
  await stream.close()
}
