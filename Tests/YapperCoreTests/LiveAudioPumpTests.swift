import Foundation
import Testing

@testable import YapperCore

private actor PumpFakeTransport: LiveTransport {
  private let transcript: String
  private let writeDelay: Duration?
  private var storedWrites: [Data] = []
  private var storedWriteAttempts = 0
  private var storedFinishCalls = 0
  private var storedCloseCount = 0

  init(transcript: String = "ok", writeDelay: Duration? = nil) {
    self.transcript = transcript
    self.writeDelay = writeDelay
  }

  var writes: [Data] { storedWrites }
  var writeAttempts: Int { storedWriteAttempts }
  var finishCalls: Int { storedFinishCalls }
  var closeCount: Int { storedCloseCount }
  var closed: Bool { storedCloseCount > 0 }

  func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void) async throws {}
  func open(
    _ options: Options, context: CursorContext?, update: @escaping @Sendable (Transcript) -> Void
  ) async throws {}

  func write(_ pcm: Data) async throws {
    storedWriteAttempts += 1
    if let writeDelay {
      try await Task.sleep(for: writeDelay)
    }
    storedWrites.append(pcm)
  }

  func finish() async throws -> String {
    storedFinishCalls += 1
    return transcript
  }

  func close() async {
    storedCloseCount += 1
  }
}

private actor PumpGate {
  private var opened = false
  private var waiter: CheckedContinuation<Void, Never>?

  func wait() async {
    if opened { return }
    await withCheckedContinuation { waiter = $0 }
  }

  func open() {
    opened = true
    waiter?.resume()
    waiter = nil
  }
}

private actor PumpFailGate {
  private var failed = false
  private var waiter: CheckedContinuation<Void, Never>?

  func wait() async throws {
    if !failed {
      await withCheckedContinuation { waiter = $0 }
    }
    throw Problem("Handshake failed.")
  }

  func fail() {
    failed = true
    waiter?.resume()
    waiter = nil
  }
}

private final class PumpFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = false

  var value: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }

  func set() {
    lock.lock()
    stored = true
    lock.unlock()
  }
}

private func pumpWaitUntil(
  timeout: Duration = .seconds(2),
  _ condition: @Sendable () async -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while ContinuousClock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return await condition()
}

@Test func liveAudioPumpBuffersFramesDuringHandshakeAndReplaysInOrder() async throws {
  let transport = PumpFakeTransport(transcript: "buffered result")
  let gate = PumpGate()
  let pump = LiveAudioPump(
    filterPauses: false,
    retainOriginalPCM: true,
    needsTrailingSilence: false,
    openTransport: {
      await gate.wait()
      return transport
    })
  await pump.startConnecting()

  let frames = (0..<5).map { index in
    Frame(pcm: Data(repeating: UInt8(index + 1), count: 640), level: 0.1)
  }
  let enqueued = PumpFlag()
  let enqueueTask = Task {
    for frame in frames {
      try await pump.enqueue(frame)
    }
    enqueued.set()
  }
  let finishedBeforeHandshake = await pumpWaitUntil { enqueued.value }
  #expect(finishedBeforeHandshake)
  await gate.open()
  try await enqueueTask.value

  let result = try await pump.finish()
  #expect(result.transcript == "buffered result")
  let expected = frames.reduce(into: Data()) { $0.append($1.pcm) }
  let writes = await transport.writes
  let received = writes.reduce(into: Data()) { $0.append($1) }
  #expect(received == expected)
  #expect(writes.map(\.count) == [1_920, 1_280])
  #expect(result.audio.originalPCM == expected)
  #expect(result.audio.filteredPCM.isEmpty)
  #expect(result.audio.uploadPCM == expected)
  #expect(result.audio.hadSpeech)
  #expect(await transport.finishCalls == 1)
  #expect(await transport.closed)
}

@Test func liveAudioPumpCoalescesFramesAndFlushesRemainderOnFinish() async throws {
  let transport = PumpFakeTransport(transcript: "coalesced")
  let pump = LiveAudioPump(
    filterPauses: false,
    retainOriginalPCM: true,
    needsTrailingSilence: false,
    batchBytes: 1_920,
    openTransport: { transport })
  await pump.startConnecting()

  let frames = (0..<4).map { index in
    Frame(pcm: Data(repeating: UInt8(index + 1), count: 640), level: 0.1)
  }
  for frame in frames.prefix(3) {
    try await pump.enqueue(frame)
  }
  let wroteBatch = await pumpWaitUntil {
    await transport.writes.count == 1
  }
  #expect(wroteBatch)
  let firstBatch = await transport.writes
  #expect(firstBatch.map(\.count) == [1_920])

  try await pump.enqueue(frames[3])
  let result = try await pump.finish()
  #expect(result.transcript == "coalesced")
  let writes = await transport.writes
  #expect(writes.map(\.count) == [1_920, 640])
  let expected = frames.reduce(into: Data()) { $0.append($1.pcm) }
  let received = writes.reduce(into: Data()) { $0.append($1) }
  #expect(received == expected)
  #expect(result.audio.uploadPCM == expected)
  #expect(result.audio.hadSpeech)
}

@Test func liveAudioPumpSilenceTriggersNoSpeechAndClosesTransport() async throws {
  let transport = PumpFakeTransport(transcript: "unused")
  let pump = LiveAudioPump(
    filterPauses: true,
    retainOriginalPCM: true,
    needsTrailingSilence: true,
    openTransport: { transport })
  await pump.startConnecting()
  for _ in 0..<3 {
    try await pump.enqueue(Frame(pcm: Data(repeating: 0, count: 640), level: 0))
  }
  do {
    _ = try await pump.finish()
    Issue.record("Expected noSpeech for silent audio")
  } catch let problem as Problem {
    #expect(problem.reason == .noSpeech)
    #expect(problem.errorDescription == "No speech detected.")
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
  #expect(await transport.closed)
  #expect(await transport.finishCalls == 0)
  #expect(await transport.writes.isEmpty)
  let audio = await pump.audioSnapshot()
  #expect(audio.originalPCM.count == 1_920)
  #expect(audio.filteredPCM.isEmpty)
  #expect(audio.uploadPCM.isEmpty)
  #expect(!audio.hadSpeech)
}

@Test func liveAudioPumpFiltersPausesAndPadsOnlyTrailingSilenceNeeded() async throws {
  let transport = PumpFakeTransport(transcript: "filtered")
  let pump = LiveAudioPump(
    filterPauses: true,
    retainOriginalPCM: false,
    needsTrailingSilence: true,
    batchBytes: 10_000,
    openTransport: { transport })
  await pump.startConnecting()

  let speech = Data(repeating: 0x20, count: 640)
  let quiet = Data(repeating: 0, count: 640)
  try await pump.enqueue(Frame(pcm: speech, level: 0.2))
  for _ in 0..<6 {
    try await pump.enqueue(Frame(pcm: quiet, level: 0))
  }
  let result = try await pump.finish()
  #expect(result.transcript == "filtered")
  let audio = result.audio
  #expect(audio.originalPCM.isEmpty)
  #expect(audio.filteredPCM.count == 4_480)
  #expect(Data(audio.filteredPCM.prefix(640)) == speech)
  #expect(audio.uploadPCM == audio.filteredPCM)
  #expect(audio.hadSpeech)
  let writes = await transport.writes
  #expect(writes.count == 2)
  #expect(writes[0] == audio.filteredPCM)
  #expect(writes[1] == Data(repeating: 0, count: 8_960))
  #expect(writes.reduce(into: 0) { $0 += $1.count } == 4_480 + 8_960)
}

@Test func liveAudioPumpBackpressureOverflowFailsAndPreservesAudio() async throws {
  let transport = PumpFakeTransport(transcript: "slow", writeDelay: .seconds(60))
  let pump = LiveAudioPump(
    filterPauses: false,
    retainOriginalPCM: true,
    needsTrailingSilence: false,
    batchBytes: 640,
    maxBufferedBytes: 1_280,
    openTransport: { transport })
  await pump.startConnecting()

  let first = Data(repeating: 1, count: 640)
  let second = Data(repeating: 2, count: 640)
  let third = Data(repeating: 3, count: 640)
  let fourth = Data(repeating: 4, count: 640)
  try await pump.enqueue(Frame(pcm: first, level: 0.1))
  let enteredWrite = await pumpWaitUntil { await transport.writeAttempts >= 1 }
  #expect(enteredWrite)
  try await pump.enqueue(Frame(pcm: second, level: 0.1))
  do {
    try await pump.enqueue(Frame(pcm: third, level: 0.1))
    Issue.record("Expected queue overflow")
  } catch let problem as Problem {
    #expect(problem.errorDescription == "Network too slow for live dictation.")
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
  let overflowAudio = await pump.audioSnapshot()
  #expect(overflowAudio.originalPCM == first + second + third)
  #expect(overflowAudio.filteredPCM.isEmpty)
  #expect(overflowAudio.uploadPCM == overflowAudio.originalPCM)
  #expect(overflowAudio.hadSpeech)

  let attemptsBeforeCollect = await transport.writeAttempts
  await pump.collectOnly(Frame(pcm: fourth, level: 0.1))
  let retryAudio = await pump.audioSnapshot()
  #expect(retryAudio.originalPCM == first + second + third + fourth)
  let attemptsAfterCollect = await transport.writeAttempts
  #expect(attemptsAfterCollect == attemptsBeforeCollect)
  await pump.cancel()
  #expect(await transport.closed)
}

@Test func liveAudioPumpOpenFailurePropagatesAndPreservesAudio() async throws {
  let gate = PumpFailGate()
  let pump = LiveAudioPump(
    filterPauses: false,
    retainOriginalPCM: true,
    needsTrailingSilence: false,
    openTransport: {
      try await gate.wait()
      throw Problem("Handshake failed.")
    })
  await pump.startConnecting()

  let first = Data(repeating: 5, count: 640)
  let second = Data(repeating: 6, count: 640)
  try await pump.enqueue(Frame(pcm: first, level: 0.1))
  try await pump.enqueue(Frame(pcm: second, level: 0.1))
  await gate.fail()
  do {
    _ = try await pump.finish()
    Issue.record("Expected handshake failure")
  } catch let problem as Problem {
    #expect(problem.errorDescription == "Handshake failed.")
  } catch {
    Issue.record("Unexpected error: \(error)")
  }
  let audio = await pump.audioSnapshot()
  #expect(audio.originalPCM == first + second)
  #expect(audio.filteredPCM.isEmpty)
  #expect(audio.uploadPCM == audio.originalPCM)
  #expect(audio.hadSpeech)
}

@Test func liveAudioPumpCancelClosesTransportAndAborts() async throws {
  let transport = PumpFakeTransport(transcript: "unused")
  let pump = LiveAudioPump(
    filterPauses: false,
    retainOriginalPCM: true,
    needsTrailingSilence: false,
    openTransport: { transport })
  await pump.startConnecting()
  try await pump.enqueue(Frame(pcm: Data(repeating: 7, count: 640), level: 0.1))
  await pump.cancel()
  #expect(await transport.closed)
  #expect(await transport.closeCount >= 1)
  do {
    _ = try await pump.finish()
    Issue.record("Expected cancellation")
  } catch is CancellationError {
  } catch {
    Issue.record("Unexpected error: \(error)")
  }

  let pending = LiveAudioPump(
    filterPauses: false,
    retainOriginalPCM: true,
    needsTrailingSilence: false,
    openTransport: {
      try await Task.sleep(for: .seconds(60))
      return PumpFakeTransport(transcript: "unused")
    })
  await pending.startConnecting()
  let start = ContinuousClock.now
  await pending.cancel()
  let elapsed = ContinuousClock.now - start
  #expect(elapsed < .milliseconds(500))
}
