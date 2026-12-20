import Foundation
import Testing

@testable import YapperCore

/// A scripted joint network: what it answers for a frame, given how many tokens were emitted.
private struct Script {
  var answers: [String: (token: Int, duration: Int)]
  func joint(frame: Int, emitted: Int) -> (token: Int, duration: Int) {
    answers["\(frame)/\(emitted)"] ?? (token: 9, duration: 1)
  }
}

private let blank = 9

private func decode(frames: Int, _ answers: [String: (token: Int, duration: Int)]) throws -> [Int] {
  let script = Script(answers: answers)
  // The state is the tokens emitted so far, so the script can tell the steps apart.
  return try Transducer.decode(
    frames: frames, blank: blank, start: [Int](),
    advance: { token, state in state + [token] },
    joint: { frame, state in script.joint(frame: frame, emitted: state.count) })
}

/// A token moves on by its duration, and a blank only moves on.
@Test func transducerEmitsTokensAndSkipsByDuration() throws {
  let tokens = try decode(frames: 8, [
    "0/0": (token: 3, duration: 2),
    "2/1": (token: blank, duration: 3),
    "5/1": (token: 4, duration: 1),
    "6/2": (token: blank, duration: 4),
  ])
  #expect(tokens == [3, 4])
}

/// A token with duration 0 keeps the frame: the next token can come from the same frame.
@Test func transducerEmitsSeveralTokensOnOneFrame() throws {
  let tokens = try decode(frames: 3, [
    "0/0": (token: 1, duration: 0),
    "0/1": (token: 2, duration: 0),
    "0/2": (token: blank, duration: 1),
    "1/2": (token: 5, duration: 2),
  ])
  #expect(tokens == [1, 2, 5])
}

/// A blank that claims duration 0 would never leave its frame, so it moves on by one.
@Test func transducerLeavesAFrameAfterABlankWithNoDuration() throws {
  let tokens = try decode(frames: 3, [
    "0/0": (token: blank, duration: 0),
    "1/0": (token: 7, duration: 1),
    "2/1": (token: blank, duration: 0),
  ])
  #expect(tokens == [7])
}

/// A model that never stops emitting on one frame is cut off there and decoding goes on.
@Test func transducerLimitsTokensPerFrame() throws {
  var answers = [String: (token: Int, duration: Int)]()
  for emitted in 0..<50 { answers["0/\(emitted)"] = (token: 1, duration: 0) }
  answers["1/10"] = (token: 2, duration: 1)
  let tokens = try decode(frames: 2, answers)
  #expect(tokens == Array(repeating: 1, count: 10) + [2])
}

@Test func transducerDecodesNothingFromNoFrames() throws {
  #expect(try decode(frames: 0, ["0/0": (token: 1, duration: 1)]).isEmpty)
}

/// Word pieces join into text: the piece marker starts a new word.
@Test func transducerJoinsWordPieces() {
  let vocabulary = [0: "▁Eg", 1: "▁veit", 2: "▁ikkje", 3: ".", 4: "▁kva", 5: "<unk>", 6: "r"]
  #expect(Transducer.text(of: [0, 1, 2, 3], vocabulary: vocabulary) == "Eg veit ikkje.")
  #expect(Transducer.text(of: [4, 5, 6, 99], vocabulary: vocabulary) == "kvar")
  #expect(Transducer.text(of: [], vocabulary: vocabulary) == "")
}

/// Frames that a duration jumps over are never asked, whatever they would have answered.
@Test func transducerNeverReadsFramesItSkips() throws {
  let tokens = try decode(frames: 7, [
    "0/0": (token: 3, duration: 3),
    "1/1": (token: 7, duration: 1),
    "2/1": (token: 7, duration: 1),
    "3/1": (token: blank, duration: 2),
    "4/1": (token: 7, duration: 1),
    "5/1": (token: 4, duration: 1),
  ])
  #expect(tokens == [3, 4])
}

/// A duration that points past the last frame ends the walk.
@Test func transducerStopsWhenADurationLeavesTheAudio() throws {
  #expect(try decode(frames: 3, ["0/0": (token: 1, duration: 4)]) == [1])
  #expect(try decode(frames: 3, ["0/0": (token: blank, duration: 4)]) == [])
}

@Test func transducerStopsWhenCancelled() async {
  let task = Task {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      continuation.resume()
    }
    while !Task.isCancelled { await Task.yield() }
    return try decode(frames: 1_000, [:])
  }
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
}
