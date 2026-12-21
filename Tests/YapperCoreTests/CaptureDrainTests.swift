import Foundation
import Testing

@testable import YapperCore

/// A take runs on the main actor, but its audio frames must not: each frame used to resume the
/// main actor, and a Live frame hopped to the pump and back as well.
private final class Calls: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private var main = 0
  private var chunks: [Data] = []

  func record(_ chunk: Data? = nil) {
    let onMain = Thread.isMainThread
    lock.lock()
    count += 1
    if onMain { main += 1 }
    if let chunk { chunks.append(chunk) }
    lock.unlock()
  }

  var total: Int { lock.withLock { count } }
  var onMain: Int { lock.withLock { main } }
  var data: [Data] { lock.withLock { chunks } }
}

private actor DrainTransport: LiveTransport {
  private(set) var writes: [Data] = []
  func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void) async throws {}
  func open(
    _ options: Options, context: CursorContext?, update: @escaping @Sendable (Transcript) -> Void
  ) async throws {}
  func write(_ pcm: Data) async throws { writes.append(pcm) }
  func finish() async throws -> String { "done" }
  func close() async {}
}

private func frames(_ levels: [Float], bytes: Int = 640) -> [Frame] {
  levels.enumerated().map { index, level in
    Frame(pcm: Data(repeating: UInt8(index + 1), count: bytes), level: level)
  }
}

private func stream(_ frames: [Frame], failing error: Error? = nil)
  -> AsyncThrowingStream<Frame, Error>
{
  let (stream, sink) = AsyncThrowingStream<Frame, Error>.makeStream()
  for frame in frames { sink.yield(frame) }
  sink.finish(throwing: error)
  return stream
}

@MainActor @Test func liveFramesReachThePumpOffTheMainActorInOrder() async throws {
  let transport = DrainTransport()
  let pump = LiveAudioPump(
    filterPauses: false, retainOriginalPCM: true, needsTrailingSilence: false,
    openTransport: { transport })
  let input = frames([0.1, 0.1, 0.1, 0.1, 0.1])
  let first = Calls()
  try await pump.consume(stream(input)) { first.record($0.pcm) }
  #expect(first.total == input.count)
  #expect(first.onMain == 0)
  #expect(first.data == input.map(\.pcm))
  let result = try await pump.finish()
  let expected = input.reduce(into: Data()) { $0.append($1.pcm) }
  #expect(await transport.writes.reduce(into: Data()) { $0.append($1) } == expected)
  #expect(result.audio.originalPCM == expected)
}

@MainActor @Test func liveCaptureErrorKeepsTheAudioAlreadyQueued() async throws {
  let pump = LiveAudioPump(
    filterPauses: false, retainOriginalPCM: true, needsTrailingSilence: false,
    openTransport: { DrainTransport() })
  let input = frames([0.1, 0.1])
  await #expect(throws: Problem.self) {
    try await pump.consume(stream(input, failing: Problem("Network too slow for live dictation."))) { _ in }
  }
  #expect(await pump.audioSnapshot().originalPCM == input.reduce(into: Data()) { $0.append($1.pcm) })
  await pump.cancel()
}

@Test func capturedAudioFiltersLikeThePauseFilter() {
  let input = frames([0.0, 0.0, 0.1, 0.1, 0.0, 0.0, 0.0])
  var filter = PauseFilter()
  var expectedFiltered = Data()
  var expectedOutputs: [Data] = []
  for frame in input {
    let out = filter.consume(frame.pcm, rms: frame.level)
    expectedOutputs.append(out)
    expectedFiltered.append(out)
  }

  var captured = CapturedAudio(filterPauses: true, retainOriginalPCM: false)
  let outputs = input.map { captured.consume($0) }
  #expect(outputs == expectedOutputs)
  #expect(captured.filteredPCM == expectedFiltered)
  #expect(captured.originalPCM.isEmpty)
  #expect(captured.uploadPCM == expectedFiltered)
  #expect(captured.trailingSilenceNeeded == filter.trailingSilenceNeeded)

  var plain = CapturedAudio(filterPauses: false, retainOriginalPCM: true)
  #expect(input.map { plain.consume($0) } == input.map(\.pcm))
  #expect(plain.filteredPCM.isEmpty)
  #expect(plain.originalPCM == input.reduce(into: Data()) { $0.append($1.pcm) })
  #expect(plain.uploadPCM == plain.originalPCM)
}

@MainActor @Test func batchFramesAreCollectedOffTheMainActor() async throws {
  let input = frames([0.1, 0.0, 0.1, 0.1])
  var captured = CapturedAudio(filterPauses: false, retainOriginalPCM: true)
  let first = Calls()
  let audio = Calls()
  try await captured.drain(stream(input), onFrame: { _ in first.record() }) { audio.record($0) }
  #expect(first.total == input.count)
  #expect(first.onMain == 0)
  #expect(audio.total == input.count)
  #expect(audio.onMain == 0)
  #expect(audio.data == input.map(\.pcm))
  #expect(captured.originalPCM == input.reduce(into: Data()) { $0.append($1.pcm) })
}

@MainActor @Test func batchCaptureErrorKeepsWhatWasCollected() async {
  let input = frames([0.1, 0.1, 0.1])
  var captured = CapturedAudio(filterPauses: true, retainOriginalPCM: true)
  await #expect(throws: Problem.self) {
    try await captured.drain(
      stream(input, failing: Problem("Network too slow for live dictation.")),
      onFrame: { _ in }, onAudio: { _ in })
  }
  #expect(captured.originalPCM.count == 3 * 640)
  #expect(captured.filteredPCM.count == 3 * 640)
}

/// Frames that arrive one at a time from a running producer, as the microphone delivers them.
@MainActor @Test func filteredBatchFramesFromALiveProducerPassOnOnlyAudio() async throws {
  let input = frames([0.0, 0.0, 0.1, 0.1, 0.0, 0.0])
  let (source, sink) = AsyncThrowingStream<Frame, Error>.makeStream()
  let producer = Task.detached {
    for frame in input {
      try? await Task.sleep(for: .milliseconds(2))
      sink.yield(frame)
    }
    sink.finish()
  }
  var captured = CapturedAudio(filterPauses: true, retainOriginalPCM: false)
  let audio = Calls()
  try await captured.drain(source, onFrame: { _ in }) { audio.record($0) }
  await producer.value
  var filter = PauseFilter()
  let expected = input.map { filter.consume($0.pcm, rms: $0.level) }.filter { !$0.isEmpty }
  #expect(audio.data == expected)
  #expect(audio.onMain == 0)
  #expect(captured.filteredPCM == expected.reduce(into: Data()) { $0.append($1) })
}

@MainActor @Test func cancellingTheTakeEndsTheDrainWhileFramesAreStillComing() async {
  let (source, sink) = AsyncThrowingStream<Frame, Error>.makeStream()
  let drained = Task { @MainActor in
    var captured = CapturedAudio(filterPauses: false, retainOriginalPCM: true)
    do {
      try await captured.drain(source, onFrame: { _ in }, onAudio: { _ in })
      return "finished"
    } catch is CancellationError {
      return "cancelled"
    } catch {
      return "failed"
    }
  }
  sink.yield(frames([0.1])[0])
  try? await Task.sleep(for: .milliseconds(20))
  drained.cancel()
  let outcome = await drained.value
  sink.finish()
  // A cancelled stream wait ends the loop like a stop does; either way the drain returns.
  #expect(outcome == "cancelled" || outcome == "finished")
}

@MainActor @Test func relayDeliversEveryValueInOrderOnTheMainActor() async {
  final class Received: @unchecked Sendable {
    var values: [Int] = []
    var batches = 0
  }
  let received = Received()
  let relay = MainActorRelay<Int> { batch in
    MainActor.assertIsolated()
    received.batches += 1
    received.values.append(contentsOf: batch)
  }
  await Task.detached {
    for value in 0..<200 { relay.push(value) }
  }.value
  let deadline = ContinuousClock.now + .seconds(2)
  while received.values.count < 200 && ContinuousClock.now < deadline {
    try? await Task.sleep(for: .milliseconds(5))
  }
  #expect(received.values == Array(0..<200))
  #expect(received.batches >= 1 && received.batches <= 200)
}
